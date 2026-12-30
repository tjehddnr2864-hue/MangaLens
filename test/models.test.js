import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import { afterEach, test } from "node:test";
import { cacheKeys } from "../web/lib/cache.js";
import { parseCode } from "../web/lib/custom.js";
import { parseGlossary, placeOf, workFor } from "../web/lib/glossary.js";
import { costOf, findModel, formatModelLabel, pickRecommendedModels, readCatalog, translationOrder, useCustoms } from "../web/lib/models.js";
import { buildRequest, buildTextRequest } from "../web/lib/request.js";
import { DEFAULTS, normalize } from "../web/lib/settings.js";
import { createSpend } from "../web/lib/spend.js";
import { translatePage } from "../web/lib/translate.js";

afterEach(() => useCustoms([]));
const connect = (code) => { const { spec } = parseCode(code); useCustoms([spec]); return spec.id; };
const openrouterData = JSON.parse(await readFile(new URL("openrouter_models.json", import.meta.url), "utf8"));
const lines = [{ n: 1, kind: "speech", text: "約束" }];
const answer = (ko, extra = {}) => new Response(`data: ${JSON.stringify({ choices: [{ delta: { content: `{"n":1,"ko":"${ko}"}` } }] })}\n\ndata: ${JSON.stringify({ choices: [], usage: { prompt_tokens: 1000, completion_tokens: 100, ...extra } })}\n\n`);

test("OpenRouter를 요청 코드로 연결하면 reasoning 형식으로 보내고 요금을 계산한다", () => {
  const id = connect(`curl https://openrouter.ai/api/v1/chat/completions -d '{"model":"anthropic/claude-haiku-5.5"}'`);
  const catalog = readCatalog(id, openrouterData);
  const model = findModel(id, "anthropic/claude-haiku-5.5", "translation", catalog);
  const { url, headers, body } = buildTextRequest({ key: "k", model, system: "s", prompt: "p" });
  assert.deepEqual([url, headers.Authorization, body.model, body.reasoning], ["https://openrouter.ai/api/v1/chat/completions", "Bearer k", "anthropic/claude-haiku-5.5", { effort: "none" }]);
  assert.ok(catalog.some((m) => m.id === "openai/gpt-6.1-sol") && !catalog.some((m) => /image/.test(m.id)));
  const vision = buildRequest({ provider: id, key: "k", level: "fast", prompt: "p", image: { mime: "image/jpeg", base64: "AA" }, model: findModel(id, "google/gemini-helium", "vision", catalog) });
  assert.deepEqual([vision.body.model, vision.body.reasoning], ["google/gemini-helium", { effort: "minimal" }]);
});

test("모델이 추론 값을 거절하면 다음 값으로 보내고, 통한 값을 기억한다", async () => {
  const id = connect(`curl https://api.baze.co/v1/gateway/chat/completions -d '{"model":"some-new-model"}'`);
  const efforts = [], fetch = async (_url, init) => {
    const { reasoning_effort: effort } = JSON.parse(init.body);
    efforts.push(effort);
    return effort === "low" ? answer("가") : Response.json({ detail: { message: "unsupported value" } }, { status: 400 });
  };
  const models = [findModel(id, "some-new-model", "translation")];
  for (let i = 0; i < 2; i += 1) assert.deepEqual((await translatePage({ keys: { [id]: "k" }, lines, models, options: { fetch } })).failed, []);
  assert.deepEqual(efforts, ["none", "minimal", "low", "low"]);
});

test("메인과 2차 번역의 서비스를 따로 고른다", () => {
  const first = parseCode(`curl https://api.one.ai/v1/chat/completions -d '{"model":"m-1"}'`).spec;
  const second = parseCode(`curl https://api.two.ai/v1/chat/completions -d '{"model":"m-2"}'`).spec;
  useCustoms([first, second]);
  const order = (settings) => translationOrder(normalize(settings)).map((m) => `${m.provider}:${m.id}`);
  assert.deepEqual(order({ translationProvider: first.id, translationModel: "m-1", fallbackProvider: second.id, fallbackModel: "m-2" }), [`${first.id}:m-1`, `${second.id}:m-2`]);
  assert.deepEqual(order({ translationProvider: first.id, translationModel: "m-1", fallbackModel: "none" }), [`${first.id}:m-1`]);
});

test("요금표가 있으면 달러로 세고, 없으면 null이다", () => {
  const id = connect(`curl https://api.vendor.ai/v1/chat/completions -d '{"model":"m-1"}'`);
  const usage = { input: 10_000, output: 1000 };
  assert.equal(costOf(findModel(id, "m-1", "translation", [{ id: "m-1", name: "m-1", price: [0.1, 0.5] }]), usage), 0.0015);
  assert.equal(costOf(findModel(id, "m-1", "translation", []), usage), null);
});

test("하루 상한($)에 닿으면 부르지 않고, 날이 바뀌면 다시 센다", async () => {
  const id = connect(`curl https://api.vendor.ai/v1/chat/completions -d '{"model":"m-1"}'`);
  const catalog = [{ id: "m-1", name: "m-1", price: [10, 50] }];
  const saved = {}, storage = { get: async () => structuredClone(saved), set: async (v) => { Object.assign(saved, structuredClone(v)); } };
  let now = new Date(2026, 11, 27, 23, 50), calls = 0;
  const run = async (spend) => {
    await spend.load();
    const meter = spend.meter({ dailyUsd: 0.01 });
    const r = await translatePage({ keys: { [id]: "k" }, lines, models: [findModel(id, "m-1", "translation", catalog)], spend: meter, options: { fetch: async () => { calls += 1; return answer("약속"); } } });
    await spend.saved();
    return r.stopped?.action ?? null;
  };
  assert.equal(await run(createSpend(storage, () => now)), null);
  assert.ok(saved.spent.usd > 0.01);
  assert.equal(await run(createSpend(storage, () => now)), "limit");
  now = new Date(2026, 11, 28, 0, 1);
  assert.equal(await run(createSpend(storage, () => now)), null);
  assert.equal(calls, 2);
});

test("번역 모델이나 용어집을 바꾸면 번역만, Vision을 바꾸면 둘 다 새로 한다", async () => {
  const key = (settings, glossary) => cacheKeys("aW1n", { ...DEFAULTS, reader: "hybrid", ...settings }, glossary);
  const base = await key(), model = await key({ translationModel: "gpt-6-sol" }), book = await key({}, "田中 = 다나카"), vision = await key({ level: "precise" });
  assert.deepEqual([model.vision, book.vision], [base.vision, base.vision]);
  assert.equal(new Set([base.lines, model.lines, book.lines, vision.lines]).size, 4);
  assert.notEqual(vision.vision, base.vision);
});

test("용어집을 읽고, 주소로 작품을 찾는다", () => {
  assert.deepEqual(parseGlossary("田中 = 다나카\n佐藤→사토\n\n다나카는 반말을 쓴다"), { names: [{ ja: "田中", ko: "다나카" }, { ja: "佐藤", ko: "사토" }], notes: "다나카는 반말을 쓴다" });
  assert.equal(placeOf("https://a.com/title/chapter-1/?p=2"), "https://a.com/title/");
  const works = [{ id: "a", name: "A" }, { id: "b", name: "B" }], places = { "https://a.com/title/": "a", "https://a.com/": "b", "https://a.com/off/": "" };
  assert.deepEqual(["https://a.com/title/chapter-9", "https://a.com/x", "https://a.com/off/1", "https://c.com/"].map((url) => workFor(url, { works, places })?.id ?? null), ["a", "b", null, null]);
});

test("추천 번역 모델 라인업을 상단 순서대로 고르고, 비공식 DeepSeek 무검열 버전을 구분한다", () => {
  const catalog = [
    { id: "other/random-chat", name: "Random Chat", group: "other" },
    { id: "google/gemma-4-27b-it", name: "Gemma 4 27B", group: "google" },
    { id: "google/gemini-3-flash-preview", name: "Gemini 3 Flash Preview", group: "google" },
    { id: "x-ai/grok-4.1-fast", name: "Grok 4.1 Fast", group: "x-ai" },
    { id: "anthropic/claude-haiku-5.5", name: "Claude Haiku 5.5", group: "anthropic" },
    { id: "openai/gpt-6-luna", name: "GPT-6 Luna", group: "openai" },
    { id: "arnict/deepseek-v4.1-flash-1214-uncensored", name: "DeepSeek V4.1 Flash 1214 Uncensored (FP8)", group: "arnict" },
    { id: "dealignai/deepseek-v4.1-flash-1214-uncensored", name: "DeepSeek V4.1 Flash 1214 Uncensored", group: "dealignai" },
    { id: "deepseek/deepseek-v4.1-flash-1214-uncensored", name: "DeepSeek V4.1 Flash 1214 Uncensored", group: "deepseek" },
    { id: "deepseek/deepseek-v4.1-flash", name: "DeepSeek V4.1 Flash", group: "deepseek" },
  ];
  const rec = pickRecommendedModels(catalog);
  assert.equal(rec[0].id, "deepseek/deepseek-v4.1-flash");
  assert.deepEqual(rec.slice(1, 4).map((m) => formatModelLabel(m, catalog)), [
    "[arnict] DeepSeek V4.1 Flash 1214 Uncensored (FP8)",
    "[dealignai] DeepSeek V4.1 Flash 1214 Uncensored",
    "[deepseek] DeepSeek V4.1 Flash 1214 Uncensored",
  ]);
  assert.deepEqual(rec.slice(4).map((m) => m.id), [
    "openai/gpt-6-luna",
    "anthropic/claude-haiku-5.5",
    "x-ai/grok-4.1-fast",
    "google/gemini-3-flash-preview",
    "google/gemma-4-27b-it",
  ]);
});
