import assert from "node:assert/strict";
import { afterEach, test } from "node:test";
import { parseCode } from "../web/lib/custom.js";
import { costOf, findModel, readCatalog, translationOrder, useCustoms } from "../web/lib/models.js";
import { buildRequest, buildTextRequest } from "../web/lib/request.js";
import { normalize } from "../web/lib/settings.js";
import { translatePage } from "../web/lib/translate.js";
import { mergeVision, parseVision, readRegions } from "../web/lib/vision.js";

afterEach(() => useCustoms([]));
const connect = (code) => { const { spec } = parseCode(code); useCustoms([spec]); return spec.id; };
const image = { mime: "image/jpeg", base64: "AAAA" };
const reply = (status, body, headers = {}) => new Response(typeof body === "string" ? body : JSON.stringify(body), { status, headers });
const openai = (text) => ({ model: "m", choices: [{ message: { content: text }, finish_reason: "stop" }], usage: { prompt_tokens: 10, completion_tokens: 5 } });

function fake(...replies) {
  const sent = [], waited = [];
  return { sent, waited, options: {
    fetch: async (url, init) => { sent.push({ url, headers: init.headers, body: JSON.parse(init.body) }); const r = replies.shift(); if (r instanceof Error) throw r; return r; },
    sleep: async (ms) => { waited.push(ms); },
  } };
}

test("연결한 API 형식에 따라 Vision 요청을 만든다", () => {
  const geminiId = connect(`curl "https://generativelanguage.googleapis.com/v1beta/models/gemini-3-flash-preview:generateContent"`);
  const gReq = buildRequest({ provider: geminiId, key: "k", level: "fast", prompt: "p", image, model: findModel(geminiId, "gemini-3-flash-preview", "vision") });
  assert.ok(!gReq.url.includes("k") && gReq.headers["x-goog-api-key"] === "k");
  assert.equal(gReq.body.generationConfig.mediaResolution, "MEDIA_RESOLUTION_HIGH");

  const openRouterId = connect(`curl https://openrouter.ai/api/v1/chat/completions -d '{"model":"google/gemini-helium"}'`);
  const oReq = buildRequest({ provider: openRouterId, key: "k", level: "fast", prompt: "p", image, model: findModel(openRouterId, "google/gemini-helium", "vision") });
  assert.deepEqual(oReq.body.reasoning, { effort: "none" });
});

test("코드 블록, 배열, 잘린 줄이 섞여도 온전한 답만 읽는다", () => {
  const text = '```json\n[{"n":1,"kind":"speech","text":"え{？}"},\n{"n":"2","kind":"sfx","text":"ドン"}]\n{"n":9,"kind":"speech","text":"x"}\n{"n":3,"kind":"speech","text":""}\n{"n":4,"kind":"none","text":""}\n{"n":5,"kind":"speech","te';
  const results = parseVision(text, [1, 2, 3, 4, 5]);
  assert.deepEqual([...results.keys()], [1, 2, 4]);
  assert.equal(results.get(1).source, "え{？}");
});

test("빠진 번호만 추론을 한 단계 올려 다시 묻는다", async () => {
  const id = connect(`curl https://api.vendor.ai/v1/chat/completions -d '{"model":"vision-1"}'`);
  const model = findModel(id, "vision-1", "vision");
  const f = fake(reply(200, openai('{"n":1,"kind":"speech","text":"あ"}')), reply(200, openai('{"n":2,"kind":"speech","text":"い"}')));
  const r = await readRegions({ provider: id, key: "k", model, image, numbers: [1, 2], options: f.options });
  assert.deepEqual([...r.results.keys()], [1, 2]);
  assert.deepEqual(f.sent.map((s) => s.body.reasoning_effort), ["none", "low"]);
});

test("효과음은 빼고, 답이 없는 대사는 버리지 않는다", () => {
  const region = (order, extra = {}) => ({ order, kind: "speech", detectorClass: "text_bubble", source: "機械", weak: false, needsVision: true, ...extra });
  const free = { kind: "undetermined", detectorClass: "text_free" };
  const merged = mergeVision([region(1), region(2, free), region(3), region(4, { ...free, weak: true }), region(5, { needsVision: false })],
    new Map([[1, { kind: "sfx", source: "ドキッ" }], [2, { kind: "sfx", source: "ドン" }]]));
  assert.deepEqual(merged.map((r) => [r.order, r.translate, r.uncertain]), [[1, true, false], [2, false, false], [3, true, true], [5, true, false]]);
});
