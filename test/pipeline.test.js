import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import { afterEach, test } from "node:test";
import { bundle } from "../scripts/build_content.mjs";
import { fitBox } from "../web/content/geometry.js";
import { parseCode } from "../web/lib/custom.js";
import { useCustoms } from "../web/lib/models.js";
import { processPage } from "../web/lib/pipeline.js";
import { DEFAULTS, normalize, pace } from "../web/lib/settings.js";
import { translationSystem } from "../web/lib/translate.js";

afterEach(() => useCustoms([]));
const region = (order, extra = {}) => ({ id: `r0${order}`, order, kind: "speech", detectorClass: "text_bubble", source: `せりふ${order}`, weak: false, needsVision: false, ...extra });
const sheet = { mime: "image/jpeg", base64: "eA==", numbers: [2, 3] };

function registerProviders() {
  const vision = parseCode(`curl "https://generativelanguage.googleapis.com/v1beta/models/gemini-helium:generateContent"`).spec;
  const text = parseCode(`curl https://api.openai.com/v1/chat/completions -d '{"model":"gpt-6-luna"}'`).spec;
  const fallback = parseCode(`curl https://api.x.ai/v1/chat/completions -d '{"model":"grok-4-1-fast"}'`).spec;
  useCustoms([vision, text, fallback]);
  return { vision, text, fallback };
}

/** Vision은 늦게, 번역은 바로 답하는 가짜 서버. */
function setup({ regions = [region(1), region(2, { needsVision: true }), region(3, { needsVision: true, kind: "undetermined", detectorClass: "text_free" })], settings = {}, vision, key = "k", ...rest } = {}) {
  const { vision: v, text: t, fallback: fb } = registerProviders();
  const events = [], sent = [], asked = [];
  const fetch = async (url, init) => {
    const body = JSON.parse(init.body);
    sent.push({ url, body });
    if (url.includes("googleapis.com")) {
      await new Promise((resolve) => setTimeout(resolve, 30));
      return vision ?? Response.json({ candidates: [{ content: { parts: [{ text: '{"n":2,"kind":"speech","text":"直した"}\n{"n":3,"kind":"sfx","text":"ドン"}' }] } }] });
    }
    const ask = body.messages.at(-1).content.match(/numbers: ([\d, ]+)/)[1].split(", ");
    return new Response(ask.map((n) => `data: ${JSON.stringify({ choices: [{ delta: { content: `{"n":${n},"ko":"번역${n}"}\n` } }] })}\n\n`).join("") + "data: [DONE]\n\n");
  };
  const mergedSettings = normalize({
    reader: "hybrid",
    provider: v.id, visionModel: "gemini-helium",
    translationProvider: t.id, translationModel: "gpt-6-luna",
    fallbackProvider: fb.id, fallbackModel: "grok-4-1-fast",
    ...settings,
  });
  const run = processPage({
    image: "aQ==", settings: mergedSettings, getKey: async () => key, emit: (e) => events.push(e), options: { fetch, sleep: async () => {} },
    ...rest,
    native: async (request) => { asked.push(request); return request.action === "erase" ? { width: 1, height: 1, regions: [] } : { regions, ...(request.sheet === "none" ? {} : { sheet }) }; },
  });
  return { run, events, sent, asked, ids: { vision: v.id, text: t.id, fallback: fb.id } };
}
const lines = (events) => events.filter((e) => e.type === "line").map((e) => [e.id, e.ko]);

test("확실한 대사는 Vision을 기다리지 않고 먼저 번역하고, 효과음은 뺀다", async () => {
  const { run, events, sent } = setup();
  const result = await run;
  assert.deepEqual(lines(events), [["r01", "번역1"], ["r02", "번역2"]]);
  assert.equal(result.state, "done");
  const texts = sent.filter((s) => s.body.messages);
  assert.match(texts[1].body.messages[1].content, /"text":"せりふ1","ko":"번역1"/);
  assert.match(texts[1].body.messages[1].content, /numbers: 2$/);
});

test("Vision이 실패해도 기기에서 읽은 글자로 번역하고 알린다", async () => {
  const { run, events } = setup({ vision: new Response("{}", { status: 403 }) });
  await run;
  assert.deepEqual(lines(events).map(([id]) => id), ["r01", "r02", "r03"]);
  assert.ok(events.some((e) => e.type === "notice" && e.action === "model"));
});

test("기기 전용이면 이미지를 클라우드로 보내지 않는다", async () => {
  const { run, sent, asked } = setup({ settings: { reader: "device" } });
  await run;
  assert.ok(sent.every((s) => !JSON.stringify(s.body).includes("image")));
  assert.equal(asked.find((a) => a.action === "read").sheet, "none");
});

test("글자가 없는 이미지는 API를 부르지 않고, 키나 연결이 없으면 알린다", async () => {
  const empty = setup({ regions: [] });
  assert.equal((await empty.run).state, "empty");
  assert.equal(empty.sent.length, 0);
  await assert.rejects(setup({ key: null }).run, { action: "key" });
  useCustoms([]);
  await assert.rejects(processPage({
    image: "aQ==", settings: normalize({}), getKey: async () => "k", emit: () => {},
    native: async (request) => (request.action === "erase" ? { regions: [] } : { regions: [region(1)] }),
  }), { action: "key" });
});

test("원문 언어 설정이 OCR과 두 지시문에 모두 적용된다", async () => {
  for (const [language, word] of [["ja", /Japanese manga/], ["auto", /Chinese, English/]]) {
    const { run, sent, asked } = setup({ settings: { language } });
    await run;
    assert.equal(asked.find((a) => a.action === "read").language, language);
    assert.match(sent.find((s) => s.body.messages).body.messages[0].content, word);
    const prompt = sent.find((s) => s.body.contents).body.contents[0].parts[1].text;
    assert.equal(/Japanese/.test(prompt), language === "ja");
  }
  assert.notEqual(translationSystem("auto"), translationSystem("ja"));
});

test("모르는 설정값은 기본값으로 되돌리고, Mac과 iOS에서 경량 모드가 다르게 동작한다", () => {
  assert.deepEqual(normalize({ language: "xx", resize: "0%", provider: "없음", autoSites: 3 }), DEFAULTS);
  assert.equal(normalize({ resize: "60%" }).resize, "60%");
  assert.deepEqual(pace(DEFAULTS, { memoryGB: 8, phone: false }), { light: true, ahead: 1, parallel: 1, keep: 2, cores: 1 });
  assert.deepEqual(pace(DEFAULTS, { memoryGB: 16, phone: false }), { light: false, ahead: 2, parallel: 3, keep: 12, cores: 2 });
  assert.deepEqual(pace({ ...DEFAULTS, light: "on" }, { memoryGB: 16, phone: false }), { light: true, ahead: 1, parallel: 1, keep: 2, cores: 1 });
  assert.deepEqual(pace(DEFAULTS, { memoryGB: 8, phone: true }), { light: true, ahead: 1, parallel: 1, keep: 2, cores: 1 });
  assert.deepEqual(pace({ ...DEFAULTS, light: "off" }, { memoryGB: 8, phone: true }), { light: false, ahead: 1, parallel: 2, keep: 4, cores: 1 });
});

test("object-fit 여백을 빼고 그림 자리를 구한다", () => {
  const box = { width: 400, height: 200 }, natural = { width: 100, height: 100 };
  assert.deepEqual(fitBox("contain", "50% 50%", box, natural), { x: 100, y: 0, width: 200, height: 200 });
  assert.deepEqual(fitBox("cover", "50% 0%", box, natural), { x: 0, y: 0, width: 400, height: 400 });
  assert.deepEqual(fitBox("contain", "0px 0px", box, natural).x, 0);
});

test("content.js가 최신 코드로 만들어져 있다", async () => {
  assert.equal(await readFile(new URL("../web/content.js", import.meta.url), "utf8"), await bundle());
});

test("거절한 대사만 2차 모델로 넘기고, 끄면 원문으로 남긴다", async () => {
  const { text: t, fallback: fb } = registerProviders();
  for (const [fallbackModel, expected] of [["grok-4-1-fast", ["gpt-6-luna", "grok-4-1-fast"]], ["none", ["gpt-6-luna"]]]) {
    const sent = [];
    const fetch = async (_url, init) => {
      const body = JSON.parse(init.body), ask = body.messages[1].content.match(/numbers: ([\d, ]+)/)[1].split(", ");
      sent.push({ model: body.model, effort: body.reasoning_effort, ask });
      const ko = (n) => (n === "2" && body.model === "gpt-6-luna" ? "죄송하지만 번역할 수 없습니다." : `번역${n}`);
      return new Response(ask.map((n) => `data: ${JSON.stringify({ choices: [{ delta: { content: `{"n":${n},"ko":"${ko(n)}"}\n` } }] })}\n\n`).join(""));
    };
    const result = await processPage({
      image: "aQ==", settings: normalize({ reader: "device", translationProvider: t.id, translationModel: "gpt-6-luna", fallbackProvider: fb.id, fallbackModel }), getKey: async () => "k", emit: () => {}, options: { fetch, sleep: async () => {} },
      native: async (request) => (request.action === "erase" ? { regions: [] } : { regions: [region(1), region(2)] }),
    });
    assert.deepEqual(sent.map((s) => s.model), expected);
    assert.equal(result.failed, fallbackModel === "none" ? 1 : 0);
    if (sent[1]) assert.deepEqual([sent[1].ask, sent[1].effort], [["2"], "none"]);
  }
});

test("미성년자 관련 중단은 2차 모델로 넘기지 않는다", async () => {
  const { text: t, fallback: fb } = registerProviders();
  const models = [];
  const fetch = async (_url, init) => {
    models.push(JSON.parse(init.body).model);
    return new Response(`data: ${JSON.stringify({ choices: [{ delta: { content: '{"stop":"minor"}\n' } }] })}\n\n`);
  };
  const result = await processPage({
    image: "aQ==", settings: normalize({ reader: "device", translationProvider: t.id, translationModel: "gpt-6-luna", fallbackProvider: fb.id, fallbackModel: "grok-4-1-fast" }), getKey: async () => "k", emit: () => {}, options: { fetch, sleep: async () => {} },
    native: async (request) => (request.action === "erase" ? { regions: [] } : { regions: [region(1)] }),
  });
  assert.equal(result.state, "stopped");
  assert.deepEqual(models, ["gpt-6-luna"]);
});

test("끊긴 쪽을 이어서 할 때 받은 대사와 Vision 답은 다시 요청하지 않는다", async () => {
  const { run, sent, events } = setup({ known: [{ n: 1, ja: "せりふ1", ko: "번역1" }], seen: [[2, { kind: "speech", source: "直した" }], [3, { kind: "sfx", source: "ドン" }]] });
  const result = await run;
  assert.equal(sent.length, 1);
  assert.match(sent[0].body.messages[1].content, /numbers: 2$/);
  assert.deepEqual(lines(events), [["r02", "번역2"]]);
  assert.equal(result.lines.length, 2);
});

test("경량 모드는 읽기를 마친 뒤에 지우기를 시작한다", async () => {
  const { run, asked } = setup({ light: true });
  await run;
  assert.deepEqual(asked.map((a) => [a.action, a.light]), [["read", true], ["erase", true]]);
});

test("고른 모델이 오류를 내면 다른 모델로 번역했다고 알린다", async () => {
  const { vision: v, fallback: fb } = registerProviders();
  const fetch = async (url) => (url.includes("googleapis")
    ? Response.json({ error: { message: "model not available" } }, { status: 404 })
    : new Response('data: {"choices":[{"delta":{"content":"{\\"n\\":1,\\"ko\\":\\"가\\"}"}}]}\n\n'));
  const { run, events } = setup({ regions: [region(1)], settings: { translationProvider: v.id, translationModel: "gemini-2.5-flash-lite", fallbackProvider: fb.id, fallbackModel: "grok-4-1-fast", reader: "device" }, options: { fetch, sleep: async () => {} } });
  await run;
  assert.deepEqual(lines(events), [["r01", "가"]]);
  assert.match(events.find((e) => e.type === "notice").message, /gemini-2\.5-flash-lite이\(가\) 실패해 grok-4-1-fast\(으\)로/);
});

test("저장해 둔 쪽은 API를 한 번도 부르지 않는다", async () => {
  const seen = [[2, { kind: "speech", source: "直した" }], [3, { kind: "sfx", source: "ドン" }]];
  const cached = [{ n: 1, ja: "せりふ1", ko: "번역1" }, { n: 2, ja: "直した", ko: "번역2", fixed: true }];
  const { run, sent, events } = setup({ cached, seen });
  const result = await run;
  assert.equal(sent.length, 0);
  assert.deepEqual(lines(events), [["r01", "번역1"], ["r02", "번역2"]]);
  assert.deepEqual([result.state, result.failed, result.lines[1].fixed], ["done", 0, true]);
});

test("상한에 닿으면 Vision도 번역도 부르지 않는다", async () => {
  const { run, sent } = setup({ spend: { allow: () => false, add: () => {} } });
  const result = await run;
  assert.deepEqual([sent.length, result.state, result.reason], [0, "stopped", "limit"]);
});
