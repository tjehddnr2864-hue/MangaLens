// 시험용: 확장 API(browser)를 한 페이지 안에서 흉내 낸다. 웹페이지, background(iframe), 팝업(iframe)이 같은 허브를 쓴다.
(() => {
  const role = location.pathname === "/background.html" ? "background" : location.pathname === "/popup" ? "popup" : "page";
  const hub = (top.hub ??= { listeners: { page: [], background: [], popup: [] }, connects: [], storage: {}, waiting: [], ready: false });
  const copy = (value) => (value === undefined ? value : structuredClone(value));
  const event = (list) => ({ addListener: (f) => list.push(f) });
  const deliver = (target, message, sender) => new Promise((resolve) => {
    let answered = false;
    for (const f of hub.listeners[target]) if (f(copy(message), sender, (v) => resolve(copy(v))) === true) answered = true;
    if (!answered) setTimeout(resolve, 0);
  });
  const ready = () => (hub.ready ? Promise.resolve() : new Promise((resolve) => hub.waiting.push(resolve)));
  const tab = { id: 1, windowId: 1, url: top.location.href };
  const post = (url, body, init) => fetch(url, { method: "POST", headers: { "Content-Type": "application/json" }, body, ...init });
  const permissions = { request: async () => true };
  window.browser = {
    permissions,
    runtime: {
      getManifest: () => ({ version: "시험" }),
      getURL: (file) => `${location.origin}/web/${file}`,
      onMessage: event(hub.listeners[role]),
      sendMessage: async (message) => {
        await ready();
        const sender = role === "page" ? { tab, frameId: 0 } : {};
        const [reply] = await Promise.all(["background", "popup"].filter((r) => r !== role).map((r) => deliver(r, message, sender)));
        return reply;
      },
      connect: ({ name }) => {
        const make = () => { const messages = [], closes = []; return { messages, closes, onMessage: event(messages), onDisconnect: event(closes) }; };
        const a = make(), b = make();
        const link = (from, to) => Object.assign(from, { name, postMessage: (m) => { const data = copy(m); ready().then(() => to.messages.forEach((f) => f(data))); }, disconnect: () => to.closes.forEach((f) => f()) });
        link(a, b); link(b, a);
        hub.port = a;
        // background가 갑자기 종료된 상황
        hub.kill = () => { b.closes.forEach((f) => f()); a.closes.forEach((f) => f()); a.messages.length = b.messages.length = 0; };
        b.sender = { tab };
        ready().then(() => hub.connects.forEach((f) => f(b)));
        return a;
      },
      onConnect: event(hub.connects),
      sendNativeMessage: async (_app, payload) => {
        const small = { device: /phone/.test(top.location.search) ? { memoryGB: 6, phone: true } : { memoryGB: 48, phone: false }, keys: { baze: hub.key !== null, google: true, openrouter: true, ...Object.fromEntries((payload.custom ?? []).map((id) => [id, true])) }, key: { key: hub.key === null ? "" : "test" }, saveKey: { ok: true }, deleteKey: { ok: true } }[payload.action];
        return small ?? (await post("/native", JSON.stringify(payload))).json();
      },
    },
    storage: { local: { get: async (name) => copy({ [name]: hub.storage[name] ?? JSON.parse(localStorage.getItem(name) ?? "null") ?? undefined }), set: async (values) => { Object.assign(hub.storage, copy(values)); for (const [k, v] of Object.entries(values)) localStorage.setItem(k, JSON.stringify(v)); } } },
    scripting: { executeScript: async () => {} },
    tabs: { query: async () => [tab], sendMessage: (_id, message) => deliver("page", message, {}), onUpdated: event([]), captureVisibleTab: async () => { throw new Error("시험 환경에서는 캡처할 수 없습니다."); } },
  };
  if (role === "background") {
    const real = window.fetch.bind(window);
    window.fetch = (url, init) => (String(url).startsWith("https://") ? real(`/api?url=${encodeURIComponent(url)}${/refuse/.test(top.location.search) ? "&refuse=1" : ""}${/fast/.test(top.location.search) ? "&fast=1" : ""}`, { ...init, method: "POST", body: init.body ?? "{}", headers: { "Content-Type": "application/json" } }) : real(url, init));
    addEventListener("load", () => setTimeout(() => { hub.ready = true; hub.waiting.forEach((f) => f()); }, 0));
  }
})();
