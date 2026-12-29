// 페이지의 만화를 차례로 번역한다. 화면에 보이는 쪽이 먼저이고, 그다음 몇 쪽을 미리 처리한다.
const pages = new Map(); // 요소 → 쪽
let settings = null, visible = true, paused = false, busy = false, port = null, nextJob = 1, latest = null, memory = null, timing = null, cost = null, used = null;
let fresh = false; // ‘다시 번역’을 누른 동안에는 저장해 둔 번역을 쓰지 않는다.

const SILENCE = 90_000; // 이만큼 소식이 없으면 background가 멈춘 것으로 본다.

const near = (page, margin = 0) => {
  const r = page.element.getBoundingClientRect();
  return r.width > 0 && r.bottom > -margin && r.top < innerHeight + margin && r.right > -margin && r.left < innerWidth + margin;
};

function connect() {
  if (port) return port;
  port = browser.runtime.connect({ name: "mangalens" });
  port.onMessage.addListener(receive);
  port.onDisconnect.addListener(() => {
    // background가 종료되면 끝나지 않은 쪽만 다시 시작한다.
    port = null;
    interrupted();
  });
  return port;
}

/** 진행 중이던 쪽을 다시 줄 세운다. 이미 받은 대사는 넘겨서 이어서 한다. */
function interrupted() {
  for (const page of pages.values()) {
    if (page.state !== "running") continue;
    page.restarts += 1;
    Object.assign(page, { state: page.restarts > 3 ? "failed" : "waiting", job: null });
    if (page.state === "failed") badge(page, "번역이 자꾸 중단됩니다. 확장 버튼을 눌러 다시 시작해 주세요.");
  }
  if (settings) setTimeout(pump, 500);
}

/** iPhone에서는 연결이 끊겼다는 알림 없이 background가 멈추기도 한다. */
function watch() {
  if (![...pages.values()].some((page) => page.state === "running" && Date.now() - page.heard > SILENCE)) return;
  port?.disconnect();
  port = null;
  interrupted();
}

/** 주소가 바뀌었거나 사용자가 껐을 때, 이 페이지를 번역할지 다시 정한다. */
function setPaused(value) {
  if (paused === value) return;
  paused = value;
  if (paused) for (const page of pages.values()) cancel(page);
  repositionAll();
}

function scan() {
  if (!settings) return;
  setPaused(excluded.hasPage());
  const found = findImages(), alive = new Set(found.map((f) => f.element));
  for (const [element, page] of pages) if (!alive.has(element) && !(element.isConnected && element.getBoundingClientRect().width === 0)) drop(page);
  for (const item of found) {
    const old = pages.get(item.element);
    if (old?.key === item.key) continue;
    if (old) drop(old);
    const page = { ...item, state: excluded.hasImage(item.key) ? "off" : "waiting", finished: false, job: null, lines: [], view: [0, 0, 1, 1], tight: new Map(), attempts: 0, restarts: 0, seen: null, released: false, fresh };
    pages.set(item.element, page);
    attach(page); // 번역하기 전에도 끌 수 있게 단추부터 놓는다.
  }
  // 새로 나타난 쪽이 앞에 끼어들 수 있으므로 문서 순서를 다시 맞춘다.
  const order = found.map((f) => [f.element, pages.get(f.element)]);
  for (const [element, page] of order) { pages.delete(element); pages.set(element, page); }
  pump();
}

function drop(page) {
  cancel(page);
  page.host?.remove();
  resizes.unobserve(page.element);
  pages.delete(page.element);
}

function cancel(page) {
  if (page.job) port?.postMessage({ type: "cancel", job: page.job });
  page.job = null;
  if (page.state === "running") page.state = "waiting";
}

function pump() {
  control.update(settings && pages.size > 0, paused);
  if (!settings || paused) return report();
  const list = [...pages.values()], shown = list.filter((page) => near(page));
  const last = shown.length ? list.indexOf(shown.at(-1)) : -1;
  const wanted = shown.concat(last < 0 ? [] : list.slice(last + 1, last + 1 + (busy && settings.light ? 0 : settings.ahead)));
  // 빠르게 넘겨 지나간 쪽은 멈춘다. 이미 나온 대사는 남겨 두고, 돌아오면 이어서 한다.
  for (const page of list) if (page.state === "running" && !wanted.includes(page)) cancel(page);
  tidyMemory(list, shown);
  let running = list.filter((page) => page.state === "running").length;
  for (const page of wanted) {
    if (running >= (busy ? 1 : settings.parallel)) break;
    // 기기에서 글자를 읽는 일은 한 쪽씩 한다. 동시에 하면 화면에 보이는 쪽까지 늦어진다.
    if (list.some((p) => p.state === "running" && !p.read)) break;
    // 캡처로 읽어야 하는 쪽은 화면에 보일 때만 시도한다.
    if (page.state !== "waiting" || (page.needsView && !shown.includes(page))) continue;
    running += 1;
    run(page);
  }
  for (const page of list) page.toggle?.update(page.state, paused);
  report();
}

/** 멀리 지나온 쪽의 지운 조각을 내리고, 다시 가까워지면 만든다. 번역 API는 다시 부르지 않는다. */
function tidyMemory(list, shown) {
  if (!shown.length) return;
  const first = list.indexOf(shown[0]), last = list.indexOf(shown.at(-1));
  list.forEach((page, i) => {
    const far = i < first - settings.keep || i > last + settings.keep;
    if (page.state !== "done" || page.empty) return;
    if (far && !page.released) {
      page.overlay.release();
      page.released = true;
    } else if (page.released && i >= first - 1 && i <= last + 1) {
      page.released = false;
      Object.assign(page, { state: "waiting", redraw: true });
    }
  });
}

/** 이미지 하나의 번역을 끄거나 다시 켠다. 이미 번역한 쪽은 다시 요청하지 않는다. */
function toggleImage(page) {
  const off = page.state !== "off";
  if (off) cancel(page);
  page.state = off ? "off" : page.finished ? "done" : "waiting";
  if (off) badge(page, "");
  excluded.setImage(page.key, off);
  reposition(page);
  page.toggle.update(page.state, paused);
  pump();
}

async function run(page) {
  const job = nextJob++, index = [...pages.values()].indexOf(page);
  Object.assign(page, { state: "running", job, read: false, heard: Date.now() });
  attach(page);
  if (!page.redraw) badge(page, "번역 중…");
  const before = [...pages.values()].slice(0, index).reverse().find((p) => p.lines.length);
  const message = {
    type: "translate", job, redraw: page.redraw ?? false, previous: before?.lines.slice(-5) ?? [], seen: page.seen, fresh: page.fresh ?? false,
    known: [...page.numbers.values()].map(({ n, text, ko }) => ({ n, ja: text, ko })),
  };
  if (page.url && !page.local) return connect().postMessage({ ...message, url: page.url });
  let read = null;
  try { read = await readImage(page); } catch { /* 아래에서 알린다. */ }
  if (page.job !== job) return;
  if (!read) {
    page.needsView = true;
    page.attempts += 1;
    Object.assign(page, { job: null, state: page.attempts < 3 && !near(page) ? "waiting" : "failed" });
    badge(page, page.state === "failed" ? "이 사이트의 이미지를 읽을 수 없습니다." : "");
    return pump();
  }
  page.view = read.view;
  reposition(page);
  connect().postMessage({ ...message, image: read.image });
}

function receive(message) {
  const page = [...pages.values()].find((p) => p.job === message.job || (message.type === "shorter" && p.lastJob === message.job));
  if (!page) return;
  page.heard = Date.now();
  const handlers = {
    needImage() { page.local = true; page.state = "waiting"; page.job = null; run(page); },
    read() {
      page.read = true;
      busy = message.busy;
      if (message.memory) memory = message.memory;
      pump();
    },
    vision() { page.seen = message.results; },
    redrawn() {
      Object.assign(page, { state: "done", job: null, redraw: false });
      pump();
    },
    erased() { page.overlay.setErasures(message); },
    line() {
      page.numbers.set(message.id, { n: message.n, text: message.text, ko: message.ko });
      if (message.fixed) page.tight.set(message.id, null); // 전에 이미 줄여 본 대사
      // 부호뿐인 대사는 원본을 그대로 둔다.
      if (/[\p{L}\p{N}]/u.test(message.ko)) page.overlay.setLine(message.id, message.ko);
    },
    shorter() {
      const id = [...page.numbers].find(([, line]) => line.n === message.n)?.[0];
      if (!id) return;
      page.numbers.get(id).ko = message.ko;
      page.overlay.setLine(id, message.ko);
    },
    notice() { latest = { action: message.action, message: message.message }; },
    finished() {
      Object.assign(page, { state: message.state === "stopped" ? "failed" : "done", lines: message.lines, ms: message.ms, finished: message.state !== "stopped", empty: message.state === "empty", lastJob: page.job, job: null });
      timing = message.ms;
      cost = message.cost ?? null;
      if (message.used?.length || message.problem) used = message.used; // 저장해 둔 번역을 보여 줄 때는 그대로 둔다.
      badge(page, message.state === "stopped" ? latest?.message : message.failed ? `번역하지 못한 대사 ${message.failed}개${message.problem ? `. ${message.problem}` : ""}` : "");
      const long = [...page.tight.values()].filter(Boolean);
      if (long.length) port?.postMessage({ type: "shorten", job: page.lastJob, items: long });
      // 키나 크레딧 문제는 다음 쪽도 똑같이 실패하므로 멈춘다.
      if (message.state === "stopped" && ["key", "credit", "limit"].includes(latest?.action)) settings = null;
      pump();
    },
    failed() {
      Object.assign(page, { state: "failed", job: null, redraw: false });
      latest = { action: message.action, message: message.message };
      badge(page, message.message);
      if (["key", "credit"].includes(message.action)) settings = null;
      pump();
      report();
    },
  };
  handlers[message.type]?.();
}

function attach(page) {
  if (page.host?.isConnected) return reposition(page);
  const host = page.host ?? document.createElement("mangalens-overlay");
  if (!page.host) {
    host.style.cssText = ["all: initial", "position: absolute", "left: 0px", "top: 0px", "width: 1px", "height: 1px", "display: block",
      "container-type: inline-size", "pointer-events: none", `z-index: ${(parseInt(getComputedStyle(page.element).zIndex, 10) || 0) + 1}`].map((rule) => `${rule} !important`).join(";");
    page.host = host;
    page.numbers = new Map();
    page.overlay = new Overlay(host, {
      device: settings?.phone ? "phone" : "mac",
      onTight: ({ id, ko, max }) => {
        const line = page.numbers.get(id);
        if (!line || page.tight.has(id)) return;
        page.tight.set(id, { ...line, ko, max });
        if (page.state === "done") port?.postMessage({ type: "shorten", job: page.lastJob, items: [page.tight.get(id)] });
      },
    });
    const note = document.createElement("div");
    note.style.cssText = "position:absolute;top:8px;left:8px;max-width:calc(100% - 32px);padding:4px 10px;border-radius:12px;background:rgba(20,20,20,.8);color:#fff;font:12px/1.5 -apple-system,sans-serif;white-space:normal";
    note.hidden = true;
    page.note = note;
    page.overlay.root.append(note);
    page.toggle = imageButton(page.overlay.root, () => toggleImage(page));
    page.toggle.update(page.state, paused);
    resizes.observe(page.element);
  }
  // 같은 부모 안에 두어야 스크롤과 확대를 함께 따라간다.
  const anchor = page.element.tagName === "IMG" || page.element.tagName === "CANVAS" ? page.element.closest("picture") ?? page.element : null;
  if (anchor) anchor.after(host); else page.element.append(host);
  reposition(page);
}

function badge(page, text) {
  page.note.textContent = text || "";
  page.note.style.display = text ? "block" : "none";
}

function reposition(page) {
  if (!page.host?.isConnected) return;
  const width = place(page.host, page.element, page.natural, page.view);
  page.host.style.setProperty("visibility", visible && !paused && page.state !== "off" ? "visible" : "hidden", "important");
  page.toggle.show(!paused && !page.empty);
  if (width) page.overlay.resize(width);
}

const repositionAll = () => { for (const page of pages.values()) if (page.host && near(page, 2000)) reposition(page); };
const control = pageButton(async () => {
  await excluded.setPage(!paused);
  setPaused(!paused);
  scan();
});
let queued = false, scanTimer = 0;
const soon = () => {
  if (queued) return;
  queued = true;
  requestAnimationFrame(() => { queued = false; repositionAll(); pump(); });
};
const rescan = () => { clearTimeout(scanTimer); scanTimer = setTimeout(scan, 200); };

const resizes = new ResizeObserver(soon);
const ours = (node) => node.nodeName === "MANGALENS-OVERLAY" || node.nodeName === "MANGALENS-CONTROL";
new MutationObserver((records) => {
  const relevant = records.some((r) => !ours(r.target) && (r.type === "attributes" || [...r.addedNodes, ...r.removedNodes].some((node) => !ours(node))));
  if (relevant) { soon(); rescan(); }
  // 페이지가 다시 그리면서 오버레이만 지운 경우
  for (const page of pages.values()) if (page.host && !page.host.isConnected && page.element.isConnected) attach(page);
}).observe(document.documentElement, { childList: true, subtree: true, attributes: true, attributeFilter: ["src", "srcset", "style", "class"] });
addEventListener("scroll", soon, { capture: true, passive: true });
addEventListener("resize", soon);
addEventListener("load", (event) => { if (event.target?.tagName === "IMG") rescan(); }, true);
addEventListener("transitionend", soon, true);
whenBackgroundLoads(rescan);
// 이벤트 없이 바뀌는 캔버스와 위치를 가끔 확인한다.
setInterval(() => {
  if (document.hidden || !settings) return;
  watch();
  repositionAll();
  if (document.querySelector("canvas")) scan();
}, 1000);

/** 팝업이 열려 있으면 진행 상황을 알린다. 팝업은 프레임별 상황을 더해서 보여 준다. */
function report() {
  const list = [...pages.values()], count = (state) => list.filter((page) => page.state === state).length;
  browser.runtime.sendMessage({
    type: "progress", visible, paused, off: count("off"), total: list.length, done: count("done"), running: count("running"), failed: count("failed"), notice: latest, memory, timing, cost, used,
  }).catch(() => {});
}

async function start(message) {
  await excluded.load();
  // 팝업에서 직접 누르면, 꺼 두었던 페이지도 다시 켠다.
  if (message.resume) await excluded.setPage(false);
  // again: 설정을 바꾼 뒤 처음부터 다시 번역한다.
  if (message.again) for (const page of [...pages.values()]) drop(page);
  fresh = message.again;
  settings = message.settings;
  visible = true;
  latest = null;
  for (const page of pages.values()) if (page.state === "failed") Object.assign(page, { state: "waiting", attempts: 0 });
  repositionAll();
  scan();
  fresh = false;
}

browser.runtime.onMessage.addListener((message) => {
  if (message?.type === "start") start(message);
  if (message?.type === "show") {
    visible = message.visible;
    repositionAll();
  }
  if (["show", "status"].includes(message?.type)) report();
  return false;
});
