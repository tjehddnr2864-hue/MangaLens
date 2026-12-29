// 확장을 시험하는 만화 사이트. 실행: node scripts/test_site.mjs  → http://localhost:8942
// 주소 뒤에 ?mock=1을 붙이면 확장 없이 이 페이지 안에서 확장 코드를 돌리고, API는 기록해 둔 답으로 흉내 낸다.
// &fast=1은 API 응답을 열 배 빠르게 한다. &phone=1은 휴대폰으로 알린다. &refuse=1을 더하면 첫 번역 모델이 일부 대사를 거절한다.
import { spawn } from "node:child_process";
import { createHash } from "node:crypto";
import { readFile } from "node:fs/promises";
import http from "node:http";
import path from "node:path";
import readline from "node:readline";

const root = path.resolve(import.meta.dirname, ".."), PORT = 8942, IMAGE_PORT = 8943;
const load = async (file) => JSON.parse(await readFile(path.join(root, file), "utf8"));
const wait = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
const pages = [1, 2, 3, 4, 5, 6, 7];

// 네이티브 확장 대신 같은 코드를 쓰는 mangacli serve
let tool, serial = 0;
const waiting = new Map();
function native(payload) {
  if (!tool) {
    tool = spawn(path.join(root, "MangaCore/.build/release/mangacli"), ["serve"], { stdio: ["pipe", "pipe", "inherit"] });
    readline.createInterface({ input: tool.stdout }).on("line", (line) => {
      const reply = JSON.parse(line);
      waiting.get(reply.request)?.(reply);
      waiting.delete(reply.request);
    });
  }
  return new Promise((resolve) => {
    const request = String(++serial);
    waiting.set(request, resolve);
    tool.stdin.write(JSON.stringify({ ...payload, request }) + "\n");
  });
}

// 흉내 내는 API. 응답 시간은 실측한 값(Vision 약 2초, 번역 첫 줄 약 1초)이다.
const dictionary = new Map(), sheets = new Map(), log = [];
async function prepareMock() {
  const luna = (await load("translate_bench_result.json")).find((r) => r.model === "gpt-6-luna").outcomes;
  for (const outcome of luna) for (const line of outcome.lines) dictionary.set(line.text, line.ko);
}
const overlap = (a, b) => Math.max(0, Math.min(a[2], b[2]) - Math.max(a[0], b[0])) * Math.max(0, Math.min(a[3], b[3]) - Math.max(a[1], b[1]));
async function remember(payload, reply) {
  if (!reply.sheet) return;
  const digest = (data) => createHash("sha1").update(data).digest("hex"), wanted = digest(Buffer.from(payload.image, "base64"));
  for (const n of pages) {
    if (digest(await readFile(path.join(root, `samples/real/p${n}.png`))) !== wanted) continue;
    const truths = await load(`samples/real/p${n}.truth.json`);
    sheets.set(digest(reply.sheet.base64), reply.regions.map((r) => {
      const t = truths.find((t) => overlap(t.box, r.textBox) > 0.5 * (t.box[2] - t.box[0]) * (t.box[3] - t.box[1]));
      return { n: r.order, kind: t?.kind ?? "sfx", text: t?.text ?? "ドン" };
    }));
  }
}
async function mockApi(url, body, response, refuse, fast) {
  const pause = (ms) => wait(fast ? ms / 10 : ms);
  log.push({ at: Date.now(), url, body: { ...body, contents: undefined } });
  if (url.endsWith("/credits/")) {
    return response.end(JSON.stringify({ total: { remaining: 25776.55 }, monthly_allocated: { remaining: 18476.55, renewal_date: "2027-01-01T00:00:00+09:00" }, purchased: { remaining: 4800 }, org_granted: { remaining: 2500 } }));
  }
  if (/\/models(\/|\?|$)/.test(url)) {
    if (url.includes("vendor")) return response.end(JSON.stringify({ object: "list", data: ["fast-chat", "openai/gpt-6.1-sol", "deepseek/deepseek-v4.1-flash", "deepseek/broken-flash", "vendor/story-uncensored", "text-embedding-3"].map((id) => ({ id, object: "model", owned_by: "vendor" })) }));
    if (url.includes("openrouter")) return response.end(await readFile(path.join(root, "test/openrouter_models.json")));
    return response.end(JSON.stringify(url.includes("googleapis")
      ? { models: ["gemini-helium", "gemini-3.8-flash", "gemini-3-flash-preview", "gemini-3.1-flash-image"].map((id) => ({ name: `models/${id}`, displayName: id, supportedGenerationMethods: ["generateContent"] })) }
      : { data: [["claude-opus-5-6", "claude"], ["gemini-4-hydrogen", "gemini"], ["gpt-6.1-sol", "openai"], ["gpt-audio-1.5", "openai"]].map(([id, owned_by]) => ({ id, owned_by, type: "llm" })) }));
  }
  const usage = { prompt_tokens: 900, completion_tokens: 200 };
  if (url.includes(":generateContent")) {
    const [picture, prompt] = body.contents[0].parts, numbers = prompt.text.match(/regions: ([\d, ]+)/)[1].split(", ").map(Number);
    const lines = sheets.get(createHash("sha1").update(picture.inlineData.data).digest("hex")) ?? [];
    await pause(2000);
    return response.end(JSON.stringify({ usageMetadata: { promptTokenCount: 1500, candidatesTokenCount: 200 }, candidates: [{ finishReason: "STOP", content: { parts: [{ text: lines.filter((l) => numbers.includes(l.n)).map((l) => JSON.stringify(l)).join("\n") }] } }] }));
  }
  const seen = body.messages?.[0].content;
  if (Array.isArray(seen)) {
    const wanted = seen[1].text.match(/regions: ([\d, ]+)/)[1].split(", ").map(Number);
    const rows = sheets.get(createHash("sha1").update(seen[0].image_url.url.split(",")[1]).digest("hex")) ?? [];
    await pause(2000);
    return response.end(JSON.stringify({ choices: [{ finish_reason: "stop", message: { content: rows.filter((l) => wanted.includes(l.n)).map((l) => JSON.stringify(l)).join("\n") } }], usage: { ...usage, cost: 0.0023 } }));
  }
  // 어떤 요청도 받지 않는 모델
  if (/broken/.test(body.model ?? "")) { response.statusCode = 400; return response.end(JSON.stringify({ error: { message: "Provider rejected the request", code: "bad_request" } })); }
  const google = url.includes(":streamGenerateContent"), prompt = google ? body.contents[0].parts[0].text : body.messages.at(-1).content;
  response.setHeader("Content-Type", "text/event-stream");
  await pause(1000);
  const lines = [...prompt.matchAll(/^\{.*\}$/gm)].map((m) => JSON.parse(m[0])), ask = prompt.match(/numbers: ([\d, ]+)/)?.[1].split(", ").map(Number) ?? [];
  for (const n of ask) {
    const text = lines.find((l) => l.n === n)?.text;
    // refuse=1이면 첫 모델이 짝수 번호를 거절한다.
    if (refuse && !body.model.startsWith("grok") && n % 2 === 0) {
      response.write(`data: ${JSON.stringify({ choices: [{ delta: { content: JSON.stringify({ n, ko: "죄송하지만 이 대사는 번역할 수 없습니다." }) + "\n" } }] })}\n\n`);
      continue;
    }
    const content = JSON.stringify({ n, ko: dictionary.get(text) ?? `[${n}번 대사]` }) + "\n";
    response.write(`data: ${JSON.stringify(google ? { candidates: [{ content: { parts: [{ text: content }] } }] } : { choices: [{ delta: { content } }] })}\n\n`);
    await pause(80);
  }
  if (!google) response.write(`data: ${JSON.stringify({ choices: [], usage })}\n\n`);
  // 끝났다고 알린 뒤에도 연결을 닫지 않는 업체를 흉내 낸다.
  if (url.includes("hold")) return response.write("data: [DONE]\n\n");
  response.end("data: [DONE]\n\n");
}

const css = `body{margin:0;background:#222;color:#ddd;font:15px -apple-system,sans-serif}nav{padding:12px 16px;display:flex;gap:16px}a{color:#8bf}
.strip{display:flex;flex-direction:column;align-items:center;gap:12px}.strip img{width:min(100%,900px);height:auto;display:block}nav{flex-wrap:wrap}
.viewer{height:88vh;display:flex;overflow:hidden}.viewer img{width:100%;height:100%;object-fit:contain;transition:transform .2s}.big{transform:scale(1.7)}
.back{width:900px;height:1200px;margin:auto;background:url(/image/2.png) center/contain no-repeat}iframe{display:none}`;
const nav = `<nav><a href="/">세로로 넘기기</a><a href="/long">50쪽</a><a href="/viewer">한 쪽씩 보기</a><a href="/other">다른 서버의 이미지</a><a href="/special">배경, 캔버스, 지연 로딩</a></nav>`;
const image = (n, extra = "") => `<img src="/image/${n}.png" alt="${n}쪽" ${extra}>`;
const views = {
  "/": () => nav + `<div class="strip">${pages.map((n) => image(n)).join("")}</div>`,
  "/long": () => nav + `<div class="strip">${Array.from({ length: 50 }, (_, i) => `<img src="/image/${(i % 7) + 1}.png?page=${i + 1}" alt="${i + 1}쪽" width="1280" height="1810">`).join("")}</div>`,
  "/viewer": () => nav + `<nav><button id="next">다음 쪽</button><button id="zoom">확대</button></nav><div class="viewer">${image(1, 'id="page"')}</div><script src="/viewer.js"></script>`,
  "/other": () => nav + `<div class="strip">${pages.map((n) => `<img src="http://127.0.0.1:${IMAGE_PORT}/image/${n}.png" alt="${n}쪽">`).join("")}</div>`,
  "/special": () => nav + `<div class="back"></div><div class="strip"><canvas id="canvas"></canvas>${image(4, 'loading="lazy"')}</div><script src="/viewer.js"></script>`,
};
const viewer = `let n = 1; const $ = (id) => document.getElementById(id);
$("next")?.addEventListener("click", () => { n = n % 7 + 1; $("page").src = "/image/" + n + ".png"; });
$("zoom")?.addEventListener("click", () => $("page").classList.toggle("big"));
if ($("canvas")) { const i = new Image(); i.onload = () => { $("canvas").width = i.naturalWidth; $("canvas").height = i.naturalHeight; $("canvas").getContext("2d").drawImage(i, 0, 0); }; i.src = "/image/3.png"; }`;

// 한 쪽씩 넘기며 번역이 끝나기를 기다리고, 걸린 시간을 /report에 남긴다. (/long?auto=1)
const turner = `const wait = (ms) => new Promise((r) => setTimeout(r, ms)), images = [...document.querySelectorAll(".strip img")], times = [];
const send = (state) => fetch("/report", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ state, times }) });
(async () => {
  for (const image of images) {
    image.scrollIntoView();
    const start = Date.now();
    for (;;) {
      const shadow = image.nextElementSibling?.shadowRoot;
      if (shadow?.querySelector("span") && !shadow.textContent.includes("번역 중")) break;
      if (Date.now() - start > 30000) break;
      await wait(50);
    }
    times.push(Date.now() - start);
    send("running");
    await wait(300);
  }
  send("done");
})();`;
let report = null;

const files = { "/shim.js": "scripts/lib/browser_shim.js", "/content.js": "web/content.js" };
async function handle(request, response) {
  const url = new URL(request.url, "http://localhost"), mock = url.searchParams.has("mock");
  const send = (type, body) => { response.setHeader("Content-Type", `${type}; charset=utf-8`); response.end(body); };
  const picture = url.pathname.match(/^\/image\/([1-7])\.png$/);
  if (picture) return response.setHeader("Content-Type", "image/png").end(await readFile(path.join(root, `samples/real/p${picture[1]}.png`)));
  if (url.pathname === "/style.css") return send("text/css", css);
  if (url.pathname === "/viewer.js") return send("text/javascript", viewer);
  if (url.pathname === "/turner.js") return send("text/javascript", turner);
  if (url.pathname === "/report" && request.method === "GET") return send("application/json", JSON.stringify(report));
  if (views[url.pathname]) {
    // 까다로운 사이트처럼 페이지 밖의 스타일과 이미지 주소를 막는다.
    response.setHeader("Content-Security-Policy", `default-src 'self'; img-src 'self' http://127.0.0.1:${IMAGE_PORT}; style-src 'self'`);
    return send("text/html", `<!doctype html><html lang="ko"><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><title>만화 시험 사이트</title><link rel="stylesheet" href="/style.css">${views[url.pathname]()}${url.searchParams.has("auto") ? '<script src="/turner.js"></script>' : ""}${mock ? '<script src="/shim.js"></script><iframe src="/background.html"></iframe><script src="/content.js"></script>' : ""}</html>`);
  }
  if (url.pathname === "/background.html") return send("text/html", '<script src="/shim.js"></script><script type="module" src="/web/background.js"></script>');
  if (url.pathname === "/popup") return send("text/html", (await readFile(path.join(root, "web/popup.html"), "utf8")).replace("<meta charset", '<base href="/web/"><script src="/shim.js"></script><meta charset'));
  if (files[url.pathname]) return send("text/javascript", await readFile(path.join(root, files[url.pathname])));
  if (/^\/web\/[\w./-]+\.(js|css|html)$/.test(url.pathname) && !url.pathname.includes("..")) {
    return send(url.pathname.endsWith("css") ? "text/css" : "text/javascript", await readFile(path.join(root, url.pathname.slice(1))));
  }
  if (url.pathname === "/log") return send("application/json", JSON.stringify(log));
  if (url.pathname.startsWith("/gateway/")) response.setHeader("Access-Control-Allow-Origin", "*").setHeader("Access-Control-Allow-Headers", "*");
  if (request.method === "OPTIONS") return response.end();
  if (request.method === "POST" && request.headers["content-type"] === "application/json") {
    const chunks = [];
    for await (const chunk of request) chunks.push(chunk);
    const body = JSON.parse(Buffer.concat(chunks));
    if (url.pathname === "/report") {
      report = body;
      return response.end();
    }
    if (url.pathname === "/native") {
      const reply = await native(body);
      if (body.action === "read") await remember(body, reply);
      return send("application/json", JSON.stringify(reply));
    }
    if (url.pathname.startsWith("/gateway/")) return mockApi(url.pathname, body, response, false, true); // 시뮬레이터 시험용 빌드
    if (url.pathname === "/api") return mockApi(url.searchParams.get("url"), body, response, url.searchParams.has("refuse"), url.searchParams.has("fast"));
  }
  response.writeHead(404).end();
}
const safely = (request, response) => handle(request, response).catch((error) => { console.error(error); response.writeHead(500).end(); });

await prepareMock().catch(() => console.log("기록된 번역이 없어 흉내 내기(?mock=1)는 쓸 수 없습니다."));
http.createServer(safely).listen(PORT, "127.0.0.1");
http.createServer(safely).listen(IMAGE_PORT, "127.0.0.1");
console.log(`시험 사이트: http://localhost:${PORT}`);
