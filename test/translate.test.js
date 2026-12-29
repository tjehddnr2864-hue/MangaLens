import assert from "node:assert/strict";
import { afterEach, test } from "node:test";
import { parseCode } from "../web/lib/custom.js";
import { findModel, useCustoms } from "../web/lib/models.js";
import { buildTextRequest } from "../web/lib/request.js";
import { tidy, translatePage, translationPrompt, usable } from "../web/lib/translate.js";

afterEach(() => useCustoms([]));
const connect = (code) => { const { spec } = parseCode(code); useCustoms([spec]); return spec.id; };
const encoder = new TextEncoder();

function stream(route, text, { cut = false, size = 7, stop } = {}) {
  const events = [];
  for (let i = 0; i < text.length; i += 3) {
    const part = text.slice(i, i + 3);
    events.push(route === "claude" ? { type: "content_block_delta", delta: { type: "text_delta", text: part } } : { model: "m", choices: [{ delta: { content: part } }] });
  }
  if (route === "claude") {
    events.unshift({ type: "message_start", message: { model: "claude-haiku-5-5", usage: { input_tokens: 9 } } });
    if (!cut) events.push({ type: "message_delta", delta: { stop_reason: stop ?? "end_turn" }, usage: { output_tokens: 4 } });
  } else if (!cut) events.push({ choices: [], usage: { prompt_tokens: 9, completion_tokens: 4, completion_tokens_details: { reasoning_tokens: 0 } } });
  if (cut) events.push({ type: "error", error: { message: "overloaded" } });
  const bytes = encoder.encode(events.map((e) => `data: ${JSON.stringify(e)}\r\n\r\n`).join("") + (cut || route === "claude" ? "" : "data: [DONE]\n\n"));
  return new Response(new ReadableStream({ start(c) { for (let i = 0; i < bytes.length; i += size) c.enqueue(bytes.slice(i, i + size)); c.close(); } }));
}
const failure = (status, body = {}) => new Response(JSON.stringify(body), { status });
const answer = (...pairs) => pairs.map(([n, ko]) => JSON.stringify({ n, ko })).join("\n");
function fake(...replies) {
  const sent = [];
  return { sent, options: { sleep: async () => {}, fetch: async (_url, init) => { sent.push(JSON.parse(init.body)); return replies.shift(); } } };
}
const lines = [{ n: 1, kind: "speech", text: "約束したじゃないか" }, { n: 2, kind: "speech", text: "……" }, { n: 3, kind: "monologue", text: "待って" }];
const asked = (body) => body.messages.at(-1).content.match(/numbers: (.*)$/)[1];

function setupPair() {
  const claude = parseCode(`curl https://api.anthropic.com/v1/messages -d '{"model":"claude-haiku-5-5"}'`).spec;
  const openai = parseCode(`curl https://api.openai.com/v1/chat/completions -d '{"model":"gpt-6-luna"}'`).spec;
  useCustoms([claude, openai]);
  return {
    keys: { [claude.id]: "k", [openai.id]: "k" },
    models: [findModel(claude.id, "claude-haiku-5-5", "translation"), findModel(openai.id, "gpt-6-luna", "translation")],
  };
}

test("모든 번역 요청은 추론을 끄고 실시간으로 받는다", () => {
  const { models } = setupPair();
  const bodies = models.map((model) => buildTextRequest({ key: "k", model, system: "s", prompt: "p" }).body);
  assert.ok(bodies.every((b) => b.stream === true));
  assert.deepEqual(bodies[0].thinking, { type: "disabled" });
  assert.equal(bodies[1].reasoning_effort, "none");
});

test("완성된 대사부터 한 번씩 알리고, 부호뿐인 대사는 보내지 않는다", async () => {
  const { keys, models } = setupPair();
  for (const model of models) {
    const f = fake(stream(model.route, answer([1, "약속했잖아"], [3, "기다려"], [1, "중복"]))), seen = [];
    const r = await translatePage({ keys, lines, models: [model], onLine: (n, ko) => seen.push([n, ko]), options: f.options });
    assert.deepEqual(seen, [[2, "……"], [1, "약속했잖아"], [3, "기다려"]]);
    assert.equal(asked(f.sent[0]), "1, 3");
    assert.deepEqual([r.failed, r.stopped, r.calls[0].usage.output], [[], null, 4]);
  }
});

test("빠진 대사만 같은 모델에 다시 묻고, 쪽 전체는 문맥으로 함께 보낸다", async () => {
  const { keys, models } = setupPair();
  const f = fake(stream("claude", answer([1, "약속했잖아"])), stream("claude", answer([3, "기다려"])));
  const r = await translatePage({ keys, lines, models, options: f.options });
  assert.equal(asked(f.sent[1]), "3");
  assert.match(f.sent[1].messages[0].content, /約束した/);
  assert.equal(r.failed.length, 0);
});

test("거절하거나 원문을 돌려주면 그 대사만 다음 모델로 넘긴다", async () => {
  const { keys, models } = setupPair();
  const f = fake(stream("claude", answer([1, "약속했잖아"], [3, "待って"]), { stop: "refusal" }), stream("openai", answer([3, "기다려"])));
  const r = await translatePage({ keys, lines, models, options: f.options });
  assert.deepEqual(f.sent.map((b) => [b.model, asked(b)]), [["claude-haiku-5-5", "1, 3"], ["gpt-6-luna", "3"]]);
  assert.equal(r.results.get(3).model, "gpt-6-luna");
});

test("도중에 끊겨도 받은 대사는 지키고 나머지만 다시 받는다", async () => {
  const { keys, models } = setupPair();
  const f = fake(stream("claude", answer([1, "약속했잖아"]) + '\n{"n":3,"ko":"기', { cut: true }), stream("claude", answer([3, "기다려"])));
  const seen = [];
  const r = await translatePage({ keys, lines, models, onLine: (n) => seen.push(n), options: f.options });
  assert.deepEqual(seen, [2, 1, 3]);
  assert.equal(r.calls[0].stop, "interrupted");
});

test("모델 오류는 다음 모델로, 키와 충전 문제는 멈춘다", async () => {
  const { keys, models } = setupPair();
  const next = fake(failure(403), stream("openai", answer([1, "가"], [3, "나"])));
  assert.deepEqual((await translatePage({ keys, lines, models, options: next.options })).failed, []);
  const credit = fake(failure(402, { detail: { code: 6004 } }));
  const r = await translatePage({ keys, lines, models, options: credit.options });
  assert.deepEqual([r.stopped.action, r.failed, credit.sent.length], ["credit", [1, 3], 1]);
});

test("모두 실패하면 원문으로 남길 번호를 알린다", async () => {
  const { keys, models } = setupPair();
  const f = fake(stream("claude", "죄송하지만 도와드릴 수 없습니다."), stream("openai", "no"));
  const r = await translatePage({ keys, lines, models, options: f.options });
  assert.deepEqual([r.failed, f.sent.length], [[1, 3], 2]);
});

test("미성년자 성적 내용이라는 답을 받으면 다른 모델로 넘기지 않는다", async () => {
  const { keys, models } = setupPair();
  const f = fake(stream("claude", '{"stop":"minor"}'));
  const r = await translatePage({ keys, lines, models, options: f.options });
  assert.deepEqual([r.stopped.action, f.sent.length], ["content", 1]);
});

test("취소하면 바로 멈춘다", async () => {
  const { keys, models } = setupPair();
  const stop = new AbortController(), f = fake(stream("claude", answer([1, "가"])));
  const run = translatePage({ keys, lines, models, onLine: (n) => { if (n === 1) stop.abort(); }, options: { ...f.options, signal: stop.signal } });
  await assert.rejects(run, { name: "AbortError" });
  assert.equal(f.sent.length, 1);
});

test("쓸 수 없는 번역을 거르고, 앞 대사는 다섯 개까지만 보낸다", () => {
  assert.deepEqual(["", "待って", "이 대사는 번역할 수 없습니다", "에ー?", "BEER", "도와줄 수 없어"].map(usable), [false, false, false, true, true, true]);
  const previous = Array.from({ length: 8 }, (_, i) => ({ ja: `a${i}`, ko: `b${i}` }));
  const prompt = translationPrompt(lines, [1], { previous, glossary: { names: [{ ja: "田中", ko: "다나카" }], notes: "무뚝뚝하다" } });
  assert.ok(!prompt.includes("a2") && prompt.includes("a3") && prompt.includes("다나카") && prompt.includes("무뚝뚝하다"));
});

test("부호 표기를 맞추고 끝 마침표만 뗀다", () => {
  assert.deepEqual(["네！？", "에에〜", "안 돼요.", "그건... 창구......", "하나. 둘."].map(tidy), ["네!?", "에에~", "안 돼요", "그건… 창구……", "하나. 둘"]);
});

const gemini = (text, stop = "STOP") => new Response([...text].map((part, i, all) => `data: ${JSON.stringify({ modelVersion: "g", candidates: [{ content: { parts: [{ text: "생각", thought: true }, { text: part }] }, ...(i === all.length - 1 ? { finishReason: stop } : {}) }] })}\r\n\r\n`).join(""));

test("Gemini 형식으로 연결한 API는 streamGenerateContent로 보내고 사고 설정 거절 시 재시도한다", async () => {
  const id = connect(`curl "https://generativelanguage.googleapis.com/v1beta/models/gemini-3-flash-preview:generateContent"`);
  const model = findModel(id, "gemini-3-flash-preview", "translation");
  const sent = [], replies = [
    failure(400, { error: { message: "Thinking level is not supported for this model." } }),
    failure(400, { error: { message: "Thinking level is not supported for this model." } }),
    gemini(answer([1, "가"], [3, "나"])),
  ];
  const fetch = async (url, init) => { sent.push({ url, init, body: JSON.parse(init.body) }); return replies.shift(); };
  const r = await translatePage({ keys: { [id]: "g" }, lines, models: [model], options: { fetch } });
  assert.match(sent[0].url, /googleapis\.com.*gemini-3-flash-preview:streamGenerateContent\?alt=sse$/);
  assert.equal(sent[0].init.headers["x-goog-api-key"], "g");
  assert.deepEqual(sent.map((s) => s.body.generationConfig.thinkingConfig), [{ thinkingLevel: "minimal" }, { thinkingLevel: "low" }, undefined]);
  assert.deepEqual(r.failed, []);
});
