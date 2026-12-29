// 네이티브 확장(Swift), API, 웹페이지를 잇는다. API 키는 여기 메모리에만 두고 웹페이지 쪽에는 넘기지 않는다.
import { cleanCustom } from "./lib/custom.js";
import { cacheKeys, openCache } from "./lib/cache.js";
import { parseGlossary, workFor } from "./lib/glossary.js";
import { PROVIDERS, providerOf, recommended, translationOrder, useCustoms } from "./lib/models.js";
import { processPage } from "./lib/pipeline.js";
import { ApiError, listModels } from "./lib/request.js";
import { pace, readSettings } from "./lib/settings.js";
import { createSpend } from "./lib/spend.js";
import { shorten } from "./lib/translate.js";

const keys = new Map(), cache = openCache(), spend = createSpend(browser.storage.local);
const CATALOG_AGE = 24 * 60 * 60 * 1000;
const diagnostics = []; // 최근에 처리한 쪽의 기록. 메모리에만 둔다.
let deviceInfo;

/** Safari는 첫 번째 인자(앱 ID)를 무시하고 항상 이 확장의 네이티브 코드로 보낸다. */
async function native(payload) {
  const send = () => browser.runtime.sendNativeMessage("application.id", payload);
  // iPhone은 메모리가 모자라면 네이티브 코드를 도중에 종료한다. 다시 부르면 새로 뜨므로 한 번 더 해 본다.
  const reply = await send().catch(async () => {
    await new Promise((done) => setTimeout(done, 400));
    return send().catch(() => { throw new Error("글자를 읽는 중에 앱이 중단됐습니다. 다시 번역을 눌러 주세요."); });
  });
  if (!reply || reply.error) throw new Error(reply?.error ?? "앱에서 답이 없습니다.");
  return reply;
}

async function getKey(provider) {
  if (!keys.has(provider)) {
    const { key } = await native({ action: "key", provider });
    if (key) keys.set(provider, key);
  }
  return keys.get(provider) ?? null;
}

const loadSettings = () => readSettings(browser.storage.local);
const loadCustoms = async () => (await browser.storage.local.get("customs")).customs ?? [];
const device = async () => (deviceInfo ??= await native({ action: "device" }));

/** 저장해 둔 서비스별 전체 모델 목록. 팝업에서 새로 받는다. */
async function loadCatalogs() {
  const saved = (await browser.storage.local.get("catalogs")).catalogs ?? {};
  return Object.fromEntries(Object.entries(saved).map(([provider, { models }]) => [provider, models]));
}
const glossaryText = async (url) => workFor(url, (await browser.storage.local.get("glossary")).glossary)?.text ?? "";

function toBase64(buffer) {
  const bytes = new Uint8Array(buffer);
  if (bytes.toBase64) return bytes.toBase64();
  let binary = "";
  for (let i = 0; i < bytes.length; i += 0x8000) binary += String.fromCharCode(...bytes.subarray(i, i + 0x8000));
  return btoa(binary);
}

/** 이미지 주소를 받는다. 사이트가 거절하면 null을 돌려주고, 페이지 쪽에서 다른 방법을 쓴다. */
async function download(url, signal) {
  try {
    const response = await fetch(url, { credentials: "include", signal });
    const type = response.headers.get("Content-Type") ?? "";
    if (!response.ok || /^(text|application\/json)/.test(type)) return null;
    return toBase64(await response.arrayBuffer());
  } catch {
    signal.throwIfAborted();
    return null;
  }
}

// 웹페이지마다 연결 하나. 연결이 살아 있는 동안 background가 종료되지 않는다.
browser.runtime.onConnect.addListener((port) => {
  if (port.name !== "mangalens") return;
  const jobs = new Map(), written = new Map(); // 일 번호 → 저장한 대사
  const { url: pageUrl, incognito = false } = port.sender?.tab ?? {};
  /** 문제를 찾을 때 볼 기록. 대사, 주소, 키는 남기지 않는다. */
  const note = (entry) => {
    if (incognito) return;
    diagnostics.push({ at: new Date().toISOString(), ...entry });
    if (diagnostics.length > 60) diagnostics.splice(0, diagnostics.length - 60);
  };
  const post = (message) => { try { port.postMessage(message); } catch { /* 페이지가 닫혔다. */ } };

  async function run({ job, url, image, previous, known, seen, fresh, redraw }) {
    const controller = new AbortController(), { signal } = controller;
    jobs.set(job, controller);
    const started = Date.now(), traced = [];
    if (!redraw) note({ page: job, event: "시작" });
    try {
      image ??= await download(url, signal);
      if (!image) return post({ job, type: "needImage" });
      const settings = await loadSettings(), { light } = pace(settings, await device());
      if (redraw) {
        // 메모리를 비운 쪽으로 돌아왔다. 번역문은 있으므로 지운 조각만 다시 만든다.
        const erased = await native({ action: "erase", image, light });
        if (!signal.aborted) post({ job, type: "erased", ...erased });
        return post({ job, type: "redrawn" });
      }
      const text = await glossaryText(pageUrl), names = await cacheKeys(image, settings, text);
      await spend.load();
      const meter = spend.meter(settings);
      const result = await processPage({
        image, previous, known, light, glossary: parseGlossary(text), spend: meter, catalogs: await loadCatalogs(),
        seen: seen ?? (await cache.get(names.vision)), cached: fresh ? [] : (await cache.get(names.lines)) ?? [], native, getKey, signal, settings, options: { trace: (entry) => traced.push(entry) },
        emit: (event) => {
          if (event.type === "vision" && !incognito) cache.put(names.vision, event.results);
          if (!signal.aborted) post({ job, ...event });
        },
      });
      // 내용 때문에 멈춘 쪽은 남기지 않는다.
      if (result.lines.length && result.reason !== "content" && !incognito) {
        written.set(job, { key: names.lines, lines: result.lines });
        if (written.size > 30) written.delete(written.keys().next().value);
        await cache.put(names.lines, result.lines);
      }
      const { calls = [], ...rest } = result;
      note({
        page: job, event: "끝", state: result.state, reason: result.reason, seconds: (Date.now() - started) / 1000, lines: result.lines.length, failed: result.failed, traced,
        calls: calls.map((c) => ({ model: c.asked, answered: c.model, seconds: c.ms / 1000, got: c.got, stop: c.stop, refused: c.refused, error: c.error, tokens: c.usage && [c.usage.input, c.usage.output, c.usage.reasoning] })),
      });
      post({ job, type: "finished", ...rest, cost: meter.total });
    } catch (error) {
      note({ page: job, event: signal.aborted ? "취소" : "실패", seconds: (Date.now() - started) / 1000, error: signal.aborted ? undefined : String(error?.message ?? error), traced });
      if (!signal.aborted) post({ job, type: "failed", action: error instanceof ApiError ? error.action : null, message: String(error?.message ?? error) });
    } finally {
      if (jobs.get(job) === controller) jobs.delete(job);
    }
  }

  port.onMessage.addListener(async (message) => {
    if (message.type === "translate") run(message);
    if (message.type === "cancel") jobs.get(message.job)?.abort();
    if (message.type === "shorten") {
      try {
        const settings = await loadSettings(), saved = written.get(message.job);
        let { items } = message;
        await spend.load();
        const meter = spend.meter(settings);
        // 줄이기는 고른 연결 안에서만 한다. 다른 서비스의 요금을 쓰지 않게 한다.
        const models = translationOrder(settings, await loadCatalogs()).filter((model) => providerOf(model) === settings.translationProvider);
        for (const line of saved?.lines ?? []) if (items.some((item) => item.n === line.n)) line.fixed = true;
        for (const model of models.slice(0, 2)) {
          if (!items.length || !meter.allow(settings.translationProvider)) break;
          const results = await shorten({ key: await getKey(settings.translationProvider), items, model, spend: meter });
          for (const [n, ko] of results) {
            post({ job: message.job, type: "shorter", n, ko });
            const line = saved?.lines.find((l) => l.n === n);
            if (line) line.ko = ko;
          }
          items = items.filter((item) => !results.has(item.n));
        }
        // 줄인 번역을 저장해 다시 열 때 또 묻지 않는다.
        if (saved) await cache.put(saved.key, saved.lines);
      } catch { /* 줄이지 못하면 줄임표로 보여 준다. */ }
    }
  });
  port.onDisconnect.addListener(() => { for (const controller of jobs.values()) controller.abort(); });
});

/** 탭에 번역 스크립트를 넣는다. 사용자가 누르거나 자동 실행을 켠 사이트에서만 부른다. */
async function start(tabId, { again = false, resume = false } = {}) {
  const settings = pace(await loadSettings(), await device());
  await browser.scripting.executeScript({ target: { tabId, allFrames: true }, files: ["content.js"] });
  await browser.tabs.sendMessage(tabId, { type: "start", again, resume, settings: { ...settings, phone: (await device()).phone } });
}

const requests = {
  // 팝업을 여는 동안 OCR과 검출 모델을 미리 불러 첫 쪽을 앞당긴다.
  warm: () => native({ action: "warm" }),
  start: ({ tabId, again }) => start(tabId, { again, resume: true }),
  keys: async () => native({ action: "keys", custom: (await loadCustoms()).map((c) => c.id) }),
  /** 요청 코드에서 읽은 업체를 연결한다. 모델 목록을 받아 본 뒤에만 저장한다. 돌려주는 값: { id, model, count, note } */
  async addCustom({ spec, key }) {
    let custom = cleanCustom(spec);
    if (!custom) throw new Error("연결 정보를 읽을 수 없습니다.");
    if (!/^[\x21-\x7e]{4,}$/.test(key ?? "")) throw new Error("API 키를 확인해 주세요. 한글이나 빈칸이 섞여 있으면 안 됩니다.");
    const others = (await loadCustoms()).filter((c) => c.id !== custom.id);
    if (others.length >= 10) throw new Error("업체는 10곳까지 연결할 수 있습니다.");
    let models = [], note = "";
    try {
      useCustoms([...others, { ...custom, model: custom.model || "check" }]);
      models = await listModels(custom.id, key);
    } catch (error) {
      // 목록 기능이 없는 업체만 넘어간다. 틀린 키나 접속 문제는 저장하기 전에 알린다.
      if (![400, 404, 405, 501].includes(error.status) || error.action === "key") throw error;
    } finally {
      useCustoms(await loadCustoms());
    }
    if (!models.length) note = "이 업체는 모델 목록을 알려 주지 않아 코드에 있던 모델만 씁니다. 다른 모델은 그 모델이 적힌 코드를 다시 붙여 넣으세요.";
    if (models.length && !models.some((m) => m.id === custom.model)) {
      if (custom.model) note = `코드에 있던 ${custom.model}이(가) 목록에 없어 다른 모델을 골랐습니다.`;
      custom = { ...custom, model: models[0].id };
    }
    if (!custom.model) throw new Error("모델 이름을 찾지 못했습니다. model 값이 적힌 코드를 붙여 넣어 주세요.");
    await native({ action: "saveKey", provider: custom.id, key });
    keys.delete(custom.id);
    const { catalogs = {} } = await browser.storage.local.get("catalogs");
    await browser.storage.local.set({ customs: [...others, custom], catalogs: { ...catalogs, [custom.id]: { at: Date.now(), models } } });
    useCustoms([...others, custom]);
    return { id: custom.id, model: recommended(custom.id, "translation")[0].id, count: models.length, note };
  },
  async deleteCustom({ provider }) {
    await native({ action: "deleteKey", provider });
    keys.delete(provider);
    const { catalogs = {} } = await browser.storage.local.get("catalogs"), { [provider]: _gone, ...rest } = catalogs;
    const customs = (await loadCustoms()).filter((c) => c.id !== provider);
    await browser.storage.local.set({ customs, catalogs: rest });
    useCustoms(customs);
  },
  /** 서비스에서 쓸 수 있는 전체 모델. 하루에 한 번만 새로 받는다. */
  async models({ provider, refresh = false }) {
    await loadSettings(); // 직접 연결한 업체를 올려 둔다.
    if (!PROVIDERS[provider]) return [];
    const { catalogs = {} } = await browser.storage.local.get("catalogs"), saved = catalogs[provider];
    if (saved && !refresh && Date.now() - saved.at < CATALOG_AGE) return saved.models;
    const key = await getKey(provider);
    if (!key) return [];
    try {
      const models = await listModels(provider, key);
      const now = (await browser.storage.local.get("catalogs")).catalogs ?? {};
      await browser.storage.local.set({ catalogs: { ...now, [provider]: { at: Date.now(), models } } });
      return models;
    } catch (error) {
      if (saved) return saved.models;
      throw error;
    }
  },
  async diagnostics() {
    const { provider, visionModel, translationProvider, translationModel, fallbackProvider, fallbackModel, reader, level } = await loadSettings();
    const name = (id) => PROVIDERS[id]?.name ?? "없음";
    return { version: browser.runtime.getManifest().version, reader, level, vision: [name(provider), visionModel], translation: [name(translationProvider), translationModel], fallback: [name(fallbackProvider), fallbackModel], ...pace(await loadSettings(), await device()), log: diagnostics };
  },
  spent: () => spend.load(),
  cached: () => cache.count(),
  clearCache: () => cache.clear(),
  capture: (_message, sender) => browser.tabs.captureVisibleTab(sender.tab.windowId, { format: "png" }),
  async light() { return pace(await loadSettings(), await device()); },
};
// 웹페이지에 들어간 스크립트가 쓸 수 있는 요청. 나머지는 팝업에서만 받는다.
const PAGE_REQUESTS = ["capture"];

browser.runtime.onMessage.addListener((message, sender, sendResponse) => {
  const handle = Object.hasOwn(requests, message?.type) && requests[message.type];
  if (!handle || (sender.tab && !PAGE_REQUESTS.includes(message.type))) return false;
  handle(message, sender).then((value) => sendResponse({ ok: true, value }), (error) => sendResponse({ ok: false, error: String(error?.message ?? error) }));
  return true; // 비동기 응답
});

browser.tabs.onUpdated.addListener(async (tabId, change, tab) => {
  if (change.status !== "complete" || !tab.url?.startsWith("http")) return;
  const { autoSites } = await loadSettings();
  if (autoSites.includes(new URL(tab.url).origin)) start(tabId).catch(() => {});
});
