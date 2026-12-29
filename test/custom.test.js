import assert from "node:assert/strict";
import { afterEach, test } from "node:test";
import { cleanCustom, CodeError, parseCode } from "../web/lib/custom.js";
import { PROVIDERS, costOf, findModel, readCatalog, translationOrder, useCustoms } from "../web/lib/models.js";
import { buildTextRequest, listModels } from "../web/lib/request.js";
import { normalize } from "../web/lib/settings.js";
import { translatePage } from "../web/lib/translate.js";

afterEach(() => useCustoms([]));
const short = (code) => { const { spec, key } = parseCode(code); return [spec.route, spec.url, `${spec.auth.name}: ${spec.auth.prefix}`, spec.model, key]; };
const OPENAI = (url, model = "m-1") => ["openai", url, "Authorization: Bearer ", model, null];

test("cURL 코드를 읽는다", () => {
  assert.deepEqual(short(`curl https://api.vendor.ai/v1/chat/completions \\
  -H "Content-Type: application/json" \\
  -H "Authorization: Bearer $API_KEY" \\
  -d '{ "model": "m-1", "messages": [{"role": "user", "content": "Hello"}] }'`), OPENAI("https://api.vendor.ai/v1/chat/completions"));
  assert.deepEqual(short(`curl --location 'https://api.vendor.ai/openai/v1/chat/completions/' --header 'api-key: <YOUR_KEY>' --data '{"model":"m-1"}'`),
    ["openai", "https://api.vendor.ai/openai/v1/chat/completions/", "api-key: ", "m-1", null]);
  assert.deepEqual(short(`curl https://api.anthropic.com/v1/messages --header "x-api-key: $ANTHROPIC_API_KEY" --header "anthropic-version: 2023-06-01" --data '{"model": "claude-haiku-5-5"}'`),
    ["claude", "https://api.anthropic.com/v1/messages", "x-api-key: ", "claude-haiku-5-5", null]);
  assert.deepEqual(short(`curl "https://g.vendor.ai/v1beta/models/gemini-x:generateContent?key=$KEY" -H 'Content-Type: application/json' -d '{}'`),
    ["gemini", "https://g.vendor.ai/v1beta/models", "x-goog-api-key: ", "gemini-x", null]);
});

test("Python 코드를 읽는다", () => {
  assert.deepEqual(short(`from openai import OpenAI
client = OpenAI(base_url="https://api.vendor.ai/v1", api_key=os.environ["VENDOR_API_KEY"])
r = client.chat.completions.create(model="m-1", messages=[{"role": "user", "content": "hi"}])`), OPENAI("https://api.vendor.ai/v1/chat/completions"));
  assert.deepEqual(short(`import requests
BASE_URL = "https://api.vendor.ai/v1"
API_KEY = "YOUR_API_KEY_GOES_HERE"
r = requests.post(f"{BASE_URL}/chat/completions", headers={"Authorization": f"Bearer {API_KEY}", "HTTP-Referer": "https://my.site"}, json={"model": "m-1"})`), OPENAI("https://api.vendor.ai/v1/chat/completions"));
  assert.deepEqual(short(`import requests
url = "https://api.vendor.ai/v1/responses"
headers = {
    "Authorization": "Bearer " + key,
    "Content-Type": "application/json"
}
payload = {"model": "m-1", "input": "hi"}`), OPENAI("https://api.vendor.ai/v1/chat/completions"));
  assert.deepEqual(short(`import anthropic
client = anthropic.Anthropic(base_url="https://api.vendor.ai")
client.messages.create(model="m-1", max_tokens=100)`), ["claude", "https://api.vendor.ai/v1/messages", "x-api-key: ", "m-1", null]);
});

test("JavaScript 코드를 읽는다", () => {
  assert.deepEqual(short("const BASE = 'https://api.vendor.ai/v1';\nawait fetch(`${BASE}/chat/completions`, { method: 'POST', headers: { Authorization: `Bearer ${process.env.KEY}`, 'Content-Type': 'application/json' }, body: JSON.stringify({ model: 'm-1', stream: true }) });"), OPENAI("https://api.vendor.ai/v1/chat/completions"));
  assert.deepEqual(short(`import OpenAI from "openai";
const client = new OpenAI({ baseURL: "https://api.vendor.ai/v1/", apiKey: process.env.KEY });
await client.chat.completions.create({ model: "m-1", messages });`), OPENAI("https://api.vendor.ai/v1/chat/completions"));
  assert.deepEqual(short(`const client = new OpenAI(); client.responses.create({ model: "gpt-6-luna" })`), OPENAI("https://api.openai.com/v1/chat/completions", "gpt-6-luna"));
  assert.deepEqual(short(`fetch("https://api.vendor.ai/v1/chat/completions", { headers: { "X-API-Key": apiKey, "X-Region": "kr" }, body: JSON.stringify({ model: "m-1" }) })`).slice(2, 3), ["X-API-Key: "]);
});

test("코드에 적힌 진짜 키는 쓰고, 예시 키와 다른 비밀값은 남기지 않는다", () => {
  const { spec, key } = parseCode(`curl https://api.vendor.ai/v1/chat/completions -H "Authorization: Bearer sk-abcdef0123456789abcd" -H "X-Region: kr" -H "X-Secret-Token: 1234567890" -d '{"model":"m-1"}'`);
  assert.deepEqual([key, spec.extra], ["sk-abcdef0123456789abcd", { "X-Region": "kr" }]);
  assert.ok(!JSON.stringify(spec).includes("sk-"));
  assert.ok(!parseCode(`curl "https://g.vendor.ai/v1beta/models/x:generateContent?key=AIzaabcdefghijk0123456789"`).spec.url.includes("AIza"));
});

test("쓸 수 없는 코드는 까닭을 알려 준다", () => {
  for (const code of ["", "안녕하세요", "curl http://api.vendor.ai/v1/chat/completions", `curl https://user:pw@api.vendor.ai/v1/chat/completions`, "curl https://api.example.com/v1/chat/completions", "curl https://YOUR_HOST/v1/chat/completions"]) assert.throws(() => parseCode(code), CodeError, code);
  assert.equal(parseCode("curl http://localhost:1234/v1/chat/completions").spec.url, "http://localhost:1234/v1/chat/completions");
  const good = parseCode(`curl https://api.vendor.ai/v1/chat/completions -d '{"model":"m-1"}'`).spec;
  assert.equal(cleanCustom({ ...good, id: "baze" }), null);
  assert.equal(cleanCustom({ ...good, url: "javascript:alert(1)" }), null);
});

const connect = (code) => { const { spec } = parseCode(code); useCustoms([spec]); return spec.id; };
const sse = (text) => new Response(`data: ${JSON.stringify({ choices: [{ delta: { content: text } }] })}\n\ndata: ${JSON.stringify({ choices: [], usage: { prompt_tokens: 100, completion_tokens: 20, cost: 5 } })}\n\n`);
const lines = [{ n: 1, kind: "speech", text: "約束" }];

test("업체의 모델 목록을 받아 대화 모델만 남긴다", async () => {
  const id = connect(`curl https://api.vendor.ai/v1/chat/completions/ -H "api-key: $K" -d '{"model":"m-1"}'`), sent = [];
  const models = await listModels(id, "k", { fetch: async (url, init) => { sent.push([url, init.method, init.headers["api-key"], init.redirect]); return Response.json([{ id: "b/m-2", pricing: { prompt: "0.0000001", completion: "0.0000005" } }, "m-1", { id: "text-embedding-3" }, { id: "draw", type: "image" }, { id: "<script>" }, { id: "p", pricing: { prompt: 0.12, completion: 0.45 } }, { id: "q", pricing: { prompt: 0.12, completion: 0.45, unit: "per_million_tokens" } }]); } });
  assert.deepEqual(sent, [["https://api.vendor.ai/v1/models/", "GET", "k", "error"]]);
  assert.deepEqual(models.map((m) => [m.id, m.group, m.price?.map((n) => +n.toFixed(3))]), [["b/m-2", "b", [0.1, 0.5]], ["m-1", "기타", undefined], ["p", "기타", undefined], ["q", "기타", [0.12, 0.45]]].sort((a, b) => a[1].localeCompare(b[1]) || a[0].localeCompare(b[0])));
  assert.deepEqual(readCatalog(id, { models: [{ name: "models/g-1", supportedGenerationMethods: ["generateContent"] }] }).map((m) => m.id), ["g-1"]);
});

test("1차 번역으로 쓰고, 업체가 받지 않는 값은 바꿔 보낸다", async () => {
  const id = connect(`curl https://api.strict.ai/v1/chat/completions -d '{"model":"m-1"}'`), bodies = [];
  const settings = normalize({ translationProvider: id, translationModel: "m-1" });
  assert.deepEqual([settings.translationProvider, settings.translationModel], [id, "m-1"]);
  const models = translationOrder(settings);
  assert.deepEqual(models.map((m) => `${m.provider}:${m.id}`), [`${id}:m-1`]);
  const fetch = async (url, init) => {
    const body = JSON.parse(init.body);
    bodies.push(body);
    assert.deepEqual([url, init.headers.Authorization, init.redirect], ["https://api.strict.ai/v1/chat/completions", "Bearer k", "error"]);
    return body.max_tokens || body.reasoning_effort ? Response.json({ error: { message: "unsupported parameter" } }, { status: 422 }) : sse('{"n":1,"ko":"약속"}');
  };
  const r = await translatePage({ keys: { [id]: "k" }, lines, models, options: { fetch } });
  assert.deepEqual([r.failed, r.results.get(1).ko], [[], "약속"]);
  const tries = bodies.length;
  await translatePage({ keys: { [id]: "k" }, lines, models, options: { fetch } });
  assert.equal(bodies.length, tries + 1); // 통한 형식을 기억한다.
  assert.equal(costOf(models[0], { input: 100, output: 20, cost: 5 }), null);
});

test("업체를 지우면 설정이 빈 값으로 돌아간다", () => {
  const id = connect(`curl https://api.vendor.ai/v1/chat/completions -d '{"model":"m-1"}'`);
  assert.equal(normalize({ provider: id, visionModel: "m-1" }).provider, id); // Vision에도 쓴다.
  useCustoms([]);
  assert.deepEqual([PROVIDERS[id], normalize({ translationProvider: id, translationModel: "m-1" }).translationProvider, normalize({ translationProvider: id, translationModel: "m-1" }).translationModel, normalize({ provider: id, visionModel: "m-1" }).provider], [undefined, "", "", ""]);
});

test("Claude와 Gemini 형식도 그 업체의 주소로 보낸다", () => {
  const claude = connect(`curl https://api.vendor.ai/v1/messages -H "x-api-key: $K" -d '{"model":"m-1"}'`);
  let request = buildTextRequest({ key: "k", model: findModel(claude, "m-1", "translation"), system: "s", prompt: "p" });
  assert.deepEqual([request.url, request.headers["x-api-key"], request.headers["anthropic-version"], PROVIDERS[claude].models], ["https://api.vendor.ai/v1/messages", "k", "2023-06-01", "https://api.vendor.ai/v1/models?limit=1000"]);
  const gemini = connect(`curl "https://g.vendor.ai/v1beta/models/x:generateContent?key=$K"`);
  request = buildTextRequest({ key: "k", model: findModel(gemini, "x", "translation"), system: "s", prompt: "p" });
  assert.deepEqual([request.url, request.headers["x-goog-api-key"]], ["https://g.vendor.ai/v1beta/models/x:streamGenerateContent?alt=sse", "k"]);
});

test("사전 검열 없이 단일 서비스 키만으로 모델을 바로 호출한다", async () => {
  const id = connect(`curl https://api.vendor.ai/v1/chat/completions -d '{"model":"story-uncensored"}'`);
  const models = [findModel(id, "story-uncensored", "translation")];
  const sent = [];
  const fetch = async (url) => {
    sent.push(url);
    return sse('{"n":1,"ko":"약속"}');
  };
  const r = await translatePage({ keys: { [id]: "k" }, lines, models, options: { fetch } });
  assert.deepEqual(sent, ["https://api.vendor.ai/v1/chat/completions"]);
  assert.deepEqual([r.stopped, r.failed, r.results.get(1).ko], [null, [], "약속"]);
});

test("업체가 연결을 닫지 않아도 끝 표시를 받으면 바로 마친다", async () => {
  const id = connect(`curl https://api.hold.ai/v1/chat/completions -d '{"model":"m-1"}'`), models = [findModel(id, "m-1", "translation")];
  const open = (...frames) => new Response(new ReadableStream({ start(c) { for (const f of frames) c.enqueue(new TextEncoder().encode(`data: ${typeof f === "string" ? f : JSON.stringify(f)}\n\n`)); } }));
  const said = { choices: [{ delta: { content: '{"n":1,"ko":"약속"}' } }] }, end = { choices: [{ delta: {}, finish_reason: "stop" }] };
  const run = async (...frames) => {
    const started = Date.now(), r = await translatePage({ keys: { [id]: "k" }, lines, models, options: { fetch: async () => open(...frames) } });
    assert.deepEqual(r.failed, []);
    return Date.now() - started;
  };
  assert.ok((await run(said, end, "[DONE]")) < 500);
  assert.ok((await run(said, end)) < 4000); // 끝 표시마저 없으면 잠깐만 기다린다.
});

test("답 도중에 온 오류는 다시 시도하고, 까닭을 남긴다", async () => {
  const id = connect(`curl https://api.busy.ai/v1/chat/completions -d '{"model":"m-1"}'`), models = [findModel(id, "m-1", "translation")], traced = [];
  const broken = () => new Response(`data: ${JSON.stringify({ choices: [{ delta: {}, finish_reason: "error" }], error: { status: 503, message: "Service unavailable", code: "service_unavailable" } })}\n\ndata: [DONE]\n\n`);
  const run = (replies) => translatePage({ keys: { [id]: "k" }, lines, models, options: { fetch: async () => replies.shift(), sleep: async () => {}, trace: (e) => traced.push(e) } });
  assert.deepEqual((await run([broken(), sse('{"n":1,"ko":"약속"}')])).failed, []);
  assert.match(traced[0].message, /Service unavailable/);
  assert.match((await run([broken(), broken(), broken()])).calls[0].error, /Service unavailable/);
});

test("직접 연결한 업체에서는 고르지 않은 모델을 부르지 않는다", async () => {
  const id = connect(`curl https://api.pick.ai/v1/chat/completions -d '{"model":"big/sample"}'`);
  const order = (extra) => translationOrder(normalize({ translationProvider: id, translationModel: "ds/flash", ...extra })).map((m) => m.id);
  assert.deepEqual(order({ fallbackProvider: id, fallbackModel: "auto" }), ["ds/flash"]);
  assert.deepEqual(order({ fallbackProvider: id, fallbackModel: "x/second" }), ["ds/flash", "x/second"]);
  assert.equal(normalize({ fallbackProvider: id, fallbackModel: "auto" }).fallbackModel, "none");
});

test("값을 바꿔도 소용없는 거절은 바로 멈추고, 모두 거절한 모델은 다음 쪽에서 한 번만 물어본다", async () => {
  const id = connect(`curl https://api.no.ai/v1/chat/completions -d '{"model":"m-1"}'`);
  const run = async (name, message, code) => {
    let sent = 0;
    const r = await translatePage({ keys: { [id]: "k" }, lines, models: [findModel(id, name, "translation")], options: { fetch: async () => { sent += 1; return Response.json({ error: { message, code } }, { status: 400 }); } } });
    assert.match(r.calls[0].error, new RegExp(message));
    return sent;
  };
  assert.equal(await run("m-1", "Nope", "model_not_available"), 1);
  assert.ok((await run("m-2", "Bad request")) > 1);
  assert.equal(await run("m-2", "Bad request"), 1);
});

test("max_tokens를 받지 않는다고 하면 추론을 끈 채 새 이름으로 보낸다", async () => {
  const id = connect(`curl https://api.newname.ai/v1/chat/completions -d '{"model":"m-1"}'`), bodies = [];
  const fetch = async (_url, init) => { const b = JSON.parse(init.body); bodies.push(b); return b.max_tokens ? Response.json({ error: { message: "Use max_completion_tokens instead of max_tokens" } }, { status: 400 }) : sse('{"n":1,"ko":"약속"}'); };
  await translatePage({ keys: { [id]: "k" }, lines, models: [findModel(id, "m-1", "translation")], options: { fetch } });
  assert.deepEqual([bodies.length, bodies[1].reasoning_effort], [2, "none"]);
});
