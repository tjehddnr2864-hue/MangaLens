import { CodeError, parseCode } from "./lib/custom.js";
import { parseGlossary, placeOf, workFor } from "./lib/glossary.js";
import { PROVIDERS, findModel, formatModelLabel, pickRecommendedModels, priceOf, recommended } from "./lib/models.js";
import { normalize, readSettings, validResize } from "./lib/settings.js";

const $ = (id) => document.getElementById(id);
const [tab] = await browser.tabs.query({ active: true, currentWindow: true });
let settings = await readSettings(browser.storage.local);
const frames = new Map(); // 프레임별 진행 상황

async function ask(message) {
  const reply = await browser.runtime.sendMessage(message);
  if (!reply?.ok) throw new Error(reply?.error ?? "답이 없습니다. Safari를 다시 열어 주세요.");
  return reply.value;
}

// 설정 -------------------------------------------------------------
// 서비스별 전체 모델. 전에 받아 둔 목록을 먼저 보여 준다. 고르는 도중에 목록이 바뀌면 선택이 사라질 수 있다.
const catalogs = Object.fromEntries(Object.entries((await browser.storage.local.get("catalogs")).catalogs ?? {}).map(([provider, { models }]) => [provider, models]));
const fresh = new Set(); // 이번에 목록을 확인한 서비스
let savedKeys = {};
// 모델을 고르는 칸: [칸, 서비스 설정, 모델 설정, 쓰임]
const PICKERS = [["translationModel", "translationProvider", "translation"], ["fallbackModel", "fallbackProvider", "fallback"], ["visionModel", "provider", "vision"]];
const filters = {}, counts = {}, drawn = {};
for (const [id] of PICKERS) {
  const input = document.createElement("input");
  Object.assign(input, { type: "search", placeholder: "모델 이름으로 찾기", hidden: true, autocomplete: "off" });
  input.setAttribute("aria-label", "모델 이름으로 찾기");
  input.addEventListener("input", render);
  $(id).closest("label").after(input);
  filters[id] = input;
}

const group = (label, options) => {
  const node = document.createElement("optgroup");
  node.label = label;
  node.append(...options);
  return node;
};
/** 연결할 때 코드에 있던 모델을 맨 위에, 그 아래에 서비스의 전체 모델을 회사별로 보여 준다. */
function fillModels([id, providerName, use]) {
  const provider = settings[providerName], chosen = settings[id];
  if (!provider || !PROVIDERS[provider]) {
    const empty = [new Option(use === "fallback" ? "원문 그대로 두기" : "연결된 API 없음", use === "fallback" ? "none" : "")];
    const next = empty.map((o) => o.outerHTML).join("");
    if (drawn[id] !== next) $(id).replaceChildren(...empty);
    drawn[id] = next;
    $(id).value = use === "fallback" ? "none" : "";
    $(id).disabled = true;
    filters[id].hidden = true;
    counts[id] = "";
    return;
  }
  $(id).disabled = false;
  const catalog = catalogs[provider] ?? [];
  const best = recommended(provider, use);
  const featured = use === "vision" ? [] : pickRecommendedModels(catalog);
  const featuredIds = new Set(featured.map((m) => m.id));
  const codeOnly = best.filter((b) => !featuredIds.has(b.id));
  const topIds = new Set([...featuredIds, ...codeOnly.map((b) => b.id)]);
  const rest = catalog.filter((m) => !topIds.has(m.id) && !(use === "vision" && m.vision === false));
  // 띄어 쓴 낱말이 모두 들어 있으면 찾은 것으로 본다. "deepseek flash"로 deepseek-v4.1-flash를 찾는다.
  const words = filters[id].value.trim().toLowerCase().split(/\s+/).filter(Boolean);
  const hit = (m) => words.every((word) => `${formatModelLabel(m, catalog)} ${m.name} ${m.id}`.toLowerCase().includes(word));
  const shownFeatured = featured.filter((m) => m.id === chosen || !words.length || hit(m));
  const found = rest.filter((m) => m.id === chosen || hit(m));
  const matchCount = [...featured, ...rest].filter(hit).length;
  counts[id] = words.length ? `모델 ${matchCount}개를 찾았습니다. 위의 모델 칸을 눌러 골라야 바뀝니다.` : "";
  const optionOf = (m) => new Option(formatModelLabel(m, catalog), m.id);
  const groups = [];
  if (shownFeatured.length) groups.push(group("추천 모델", shownFeatured.map(optionOf)));
  if (codeOnly.length) groups.push(group("연결할 때 코드에 있던 모델", codeOnly.map(optionOf)));
  if (use === "fallback") groups.push(group("모델을 고르지 않기", [new Option("원문 그대로 두기", "none")]));
  for (const name of new Set(found.map((m) => m.group))) groups.push(group(`전체 모델: ${name}`, found.filter((m) => m.group === name).map(optionOf)));
  if (!groups.some((g) => [...g.children].some((o) => o.value === chosen))) groups.push(new Option(chosen, chosen));
  const next = groups.map((g) => g.outerHTML).join("");
  if (drawn[id] !== next) $(id).replaceChildren(...groups);
  drawn[id] = next;
  $(id).value = chosen;
  filters[id].hidden = catalog.length < 30;
}
function modelNote([id, providerName, use]) {
  const provider = settings[providerName], chosen = settings[id];
  if (!provider || !PROVIDERS[provider] || ["auto", "none", ""].includes(chosen)) return counts[id];
  const listed = catalogs[provider]?.find((m) => m.id === chosen), model = findModel(provider, chosen, use, catalogs[provider]), price = priceOf(model);
  const cost = price && `100만 토큰당 입력 $${+price[0].toFixed(3)}, 출력 $${+price[1].toFixed(3)}입니다.`;
  return [
    counts[id], model.note, cost ?? "이 업체의 요금은 알 수 없어 비용과 하루 상한에 넣지 못합니다.",
    model.generic && "추론을 끌 수 없으면 느리고 비쌀 수 있습니다.",
    model.generic && use === "vision" && listed?.vision !== true && "이미지를 읽지 못하는 모델이면 Apple OCR 결과를 씁니다.",
  ].filter(Boolean).join(" ");
}
async function loadModels(refresh = false) {
  const active = [...new Set(PICKERS.map(([, name]) => settings[name]).filter((p) => p && PROVIDERS[p]))];
  await Promise.all(active.map(async (provider) => {
    if (fresh.has(provider) && !refresh) return;
    try { catalogs[provider] = await ask({ type: "models", provider, refresh }); fresh.add(provider); } catch { /* 기존 목록 유지 */ }
  }));
  render();
}

/** 연결된 업체를 번역/2차/Vision 선택 칸과 목록에 채운다. */
function fillProviders() {
  const customs = Object.entries(PROVIDERS);
  for (const name of ["translationProvider", "fallbackProvider", "provider"]) {
    const select = document.querySelector(`[data-setting="${name}"]`);
    const options = customs.length
      ? [
        ...(name === "translationProvider" ? [] : [new Option("사용 안 함", "")]),
        ...customs.map(([id, p]) => new Option(p.name, id)),
      ]
      : [new Option("연결된 API 없음", "")];
    const next = options.map((o) => o.outerHTML).join("");
    if (drawn[name] !== next) select.replaceChildren(...options);
    drawn[name] = next;
    select.disabled = !customs.length;
  }
  $("customList").replaceChildren(...customs.map(([id, p]) => {
    const row = document.createElement("div"), name = document.createElement("span"), button = document.createElement("button");
    row.className = "connected";
    name.textContent = `${p.name}${catalogs[id]?.length ? ` (모델 ${catalogs[id].length}개)` : ""}`;
    button.textContent = "삭제";
    button.setAttribute("aria-label", `${p.name} 연결 삭제`);
    button.addEventListener("click", () => removeCustom(id, p.name));
    row.append(name, button);
    return row;
  }));
}

function render() {
  fillProviders();
  for (const picker of PICKERS) fillModels(picker);
  for (const input of document.querySelectorAll("[data-setting]")) input.value = settings[input.dataset.setting];
  for (const input of document.querySelectorAll("[data-limit]")) if (document.activeElement !== input) input.value = settings[input.dataset.limit] || "";
  const matches = (rule) => { const [name, value] = rule.split("="); return settings[name] === value; };
  for (const node of document.querySelectorAll("[data-for]")) node.hidden = !matches(node.dataset.for);
  for (const node of document.querySelectorAll("[data-unless]")) node.hidden = matches(node.dataset.unless);
  for (const [i, id] of ["translationNote", "fallbackNote", "visionNote"].entries()) $(id).textContent = modelNote(PICKERS[i]);
  const second = PROVIDERS[settings.fallbackProvider]?.name;
  $("fallbackHint").textContent = !second || settings.fallbackModel === "none"
    ? "번역 모델이 거절한 대사는 원문으로 남습니다."
    : savedKeys[settings.fallbackProvider] === false ? `${second} 키가 없어 2차 번역이 동작하지 않습니다.`
      : `번역 모델이 거절하거나 실패한 대사만 ${second}로 다시 번역합니다.`;
  const listed = [...$("resize").options].some((o) => o.value === settings.resize);
  $("resize").value = listed ? settings.resize : "custom";
  $("customRow").hidden = listed;
  if (!listed) $("custom").value = settings.resize;
  ask({ type: "light" }).then(({ light, ahead, parallel, cores }) => {
    $("pace").textContent = `${light ? "경량" : "일반"}: 코어 ${cores ?? 1}개, 동시에 ${parallel}쪽, 미리 ${ahead}쪽을 처리합니다.`;
  }, () => {});
}

async function change(name, value) {
  const picker = PICKERS.find(([, provider]) => provider === name);
  const model = picker
    ? value && PROVIDERS[value]
      ? { [picker[0]]: picker[2] === "fallback" ? "none" : recommended(value, picker[2])[0].id }
      : { [picker[0]]: picker[2] === "fallback" ? "none" : "" }
    : {};
  settings = normalize({ ...settings, ...model, [name]: value });
  await browser.storage.local.set({ settings });
  render();
  if (/provider$/i.test(name)) {
    for (const input of Object.values(filters)) input.value = "";
    loadModels();
    showKeys();
  }
  if (total().total) $("status").textContent = "바꾼 설정은 다음 쪽부터 적용됩니다. 지금 쪽은 ‘다시 번역’을 누르세요.";
}
for (const input of document.querySelectorAll("[data-setting]")) input.addEventListener("change", () => change(input.dataset.setting, input.value));
for (const input of document.querySelectorAll("[data-limit]")) input.addEventListener("change", () => change(input.dataset.limit, input.value));
$("resize").addEventListener("change", () => {
  $("customRow").hidden = $("resize").value !== "custom";
  if ($("resize").value === "custom") $("custom").focus(); else change("resize", $("resize").value);
});
$("custom").addEventListener("change", () => {
  const value = $("custom").value.trim();
  $("custom").setCustomValidity(validResize(value) ? "" : "60% 또는 1800px처럼 입력해 주세요.");
  if ($("custom").reportValidity()) change("resize", value);
});

// 번역 -------------------------------------------------------------
const site = /^https?:/.test(tab?.url ?? "") ? new URL(tab.url).origin : null;
$("auto").checked = settings.autoSites.includes(site);
$("auto").disabled = !site;
$("auto").addEventListener("change", () => {
  const others = settings.autoSites.filter((s) => s !== site);
  change("autoSites", $("auto").checked ? [...others, site] : others);
});

const total = () => [...frames.values()].reduce((sum, f) => ({
  total: sum.total + f.total, done: sum.done + f.done, running: sum.running + f.running, failed: sum.failed + f.failed, off: sum.off + f.off, paused: sum.paused || f.paused,
  memory: f.memory ?? sum.memory, timing: f.timing ?? sum.timing, cost: f.cost ?? sum.cost, used: f.used ?? sum.used, visible: f.visible, notice: f.notice ?? sum.notice,
}), { total: 0, done: 0, running: 0, failed: 0, off: 0, paused: false, visible: true, notice: null, memory: null, timing: null, cost: null, used: null });

function progress() {
  const t = total();
  $("tools").hidden = !t.total;
  $("show").textContent = t.visible ? "원문 보기" : "번역 보기";
  $("show").setAttribute("aria-pressed", String(!t.visible));
  if (!frames.size) return;
  $("status").textContent = [
    t.paused ? "이 페이지는 번역을 꺼 두었습니다. ‘이 페이지 번역’을 누르면 다시 켜집니다." : t.total ? `이미지 ${t.total}개 중 ${t.done}개 완료${t.running ? `, ${t.running}개 번역 중` : ""}${t.failed ? `, ${t.failed}개 실패` : ""}${t.off ? `, ${t.off}개 꺼 둠` : ""}` : "번역할 만한 큰 이미지를 찾지 못했습니다.",
    t.notice?.message,
  ].filter(Boolean).join(" · ");
  const seconds = (ms) => `${(ms / 1000).toFixed(1)}초`;
  $("measure").textContent = [
    t.timing?.read && `최근 쪽: 글자 읽기 ${seconds(t.timing.read)}`, t.timing?.firstLine && `첫 번역 ${seconds(t.timing.firstLine)}`, t.timing?.total && `완료 ${seconds(t.timing.total)}`,
    t.memory && `앱 메모리 ${t.memory.now}MB(최대 ${t.memory.peak}MB${t.memory.left ? `, 남은 한도 ${t.memory.left}MB` : ""})`,
  ].filter(Boolean).join(", ");
  $("usedModel").textContent = t.used?.length ? `최근 쪽을 실제로 번역한 모델: ${t.used.join(", ")}` : "";
  $("lastCost").textContent = t.cost ? `최근 쪽: ${costText(t.cost)}` : "";
  if (t.done !== lastDone) { lastDone = t.done; showSpent(); }
  if (t.notice?.action === "key") $("customs").open = true;
}
browser.runtime.onMessage.addListener((message, sender) => {
  if (message?.type === "progress" && sender.tab?.id === tab?.id) {
    frames.set(sender.frameId ?? 0, message);
    progress();
  }
  return false;
});
if (tab) browser.tabs.sendMessage(tab.id, { type: "status" }).catch(() => {});

// 비용 -------------------------------------------------------------
let lastDone = -1;
const costText = ({ usd = 0, unknown = 0 }) => [
  (usd > 0 || !unknown) && `약 $${usd < 0.01 ? usd.toFixed(5) : usd.toFixed(3)}`,
  unknown > 0 && `요금을 모르는 호출 ${unknown}번`,
].filter(Boolean).join(", ");
async function showSpent() {
  try {
    const [spent, cached] = await Promise.all([ask({ type: "spent" }), ask({ type: "cached" })]);
    $("spent").textContent = `오늘 쓴 비용: ${costText(spent)}`;
    $("cached").textContent = `저장한 번역 ${cached}쪽`;
    $("clearCache").disabled = !cached;
  } catch { /* 다음에 열 때 다시 읽는다. */ }
}
$("clearCache").addEventListener("click", async () => {
  await ask({ type: "clearCache" }).catch(() => {});
  showSpent();
});

$("diagnose").addEventListener("click", async () => {
  try {
    await navigator.clipboard.write([new ClipboardItem({ "text/plain": ask({ type: "diagnostics" }).then((report) => new Blob([JSON.stringify(report)], { type: "text/plain" })) })]);
    $("diagnosed").textContent = "복사했습니다. 대화창에 붙여 넣어 주세요.";
  } catch (error) {
    $("diagnosed").textContent = `복사하지 못했습니다. (${error.message})`;
  }
});

// 용어집 -----------------------------------------------------------
const place = /^https?:/.test(tab?.url ?? "") ? placeOf(tab.url) : null;
let book = { works: [], places: {}, ...(await browser.storage.local.get("glossary")).glossary }, work = workFor(tab?.url, book);
const NEW = "new";
function showWork(editing = Boolean(work)) {
  $("work").replaceChildren(new Option("쓰지 않음", ""), ...book.works.map((w) => new Option(w.name, w.id)), new Option("새 작품 만들기…", NEW));
  $("work").value = work?.id ?? (editing ? NEW : "");
  $("workEditor").hidden = !editing;
  $("workName").value = work?.name ?? "";
  $("workText").value = work?.text ?? "";
  $("workDelete").hidden = !work;
  $("workPlace").textContent = editing && place ? `이 주소로 시작하는 페이지에 씁니다: ${place}` : "이름 표기와 말투를 작품별로 정해 두면 쪽마다 달라지지 않습니다.";
}
const saveBook = (next) => { book = next; return browser.storage.local.set({ glossary: book }); };
$("work").disabled = !place;
$("work").addEventListener("change", async () => {
  const id = $("work").value;
  work = book.works.find((w) => w.id === id) ?? null;
  $("workStatus").textContent = "";
  showWork(id !== "");
  if (id === NEW) return $("workName").focus();
  const { [place]: _old, ...others } = book.places;
  await saveBook({ ...book, places: { ...others, [place]: id } }); // 빈 값은 이 주소에서 쓰지 않는다는 뜻이다.
});
$("workSave").addEventListener("click", async () => {
  const name = $("workName").value.trim(), text = $("workText").value.trim();
  if (!name) return ($("workStatus").textContent = "작품 이름을 입력해 주세요.");
  work = { id: work?.id ?? crypto.randomUUID(), name, text };
  await saveBook({ works: [...book.works.filter((w) => w.id !== work.id), work], places: { ...book.places, [place]: work.id } });
  const { names, notes } = parseGlossary(text);
  showWork();
  $("workStatus").textContent = `저장했습니다. 이름 ${names.length}개${notes ? "와 말투 메모" : ""}를 다음 쪽부터 씁니다. 이미 번역한 쪽은 ‘다시 번역’을 누르세요.`;
});
$("workDelete").addEventListener("click", async () => {
  await saveBook({ works: book.works.filter((w) => w.id !== work.id), places: Object.fromEntries(Object.entries(book.places).filter(([, id]) => id !== work.id)) });
  work = null;
  showWork();
  $("workStatus").textContent = "용어집을 삭제했습니다.";
});

async function start(again) {
  $("status").textContent = "시작하는 중…";
  try {
    await ask({ type: "start", tabId: tab.id, again });
  } catch (error) {
    $("status").textContent = `이 페이지에서 시작할 수 없습니다. Safari 주소창 옆 확장 버튼에서 이 사이트 접근을 허용했는지 확인해 주세요. (${error.message})`;
  }
}
$("start").addEventListener("click", () => start(false));
$("again").addEventListener("click", () => start(true));
$("show").addEventListener("click", () => browser.tabs.sendMessage(tab.id, { type: "show", visible: !total().visible }).catch(() => {}));
$("start").disabled = !site;

// API 연결 ----------------------------------------------------------
async function showKeys() {
  try {
    const saved = await ask({ type: "keys" });
    savedKeys = saved;
    render();
    const missing = !settings.translationProvider || !saved[settings.translationProvider];
    if (missing) $("customs").open = true;
    $("keyNeeded").textContent = missing ? "번역하려면 아래에서 요청 코드와 API 키를 연결해 주세요." : "";
  } catch (error) {
    $("customStatus").textContent = `앱과 연결할 수 없습니다. (${error.message})`;
  }
}

const KINDS = { openai: "OpenAI 호환", claude: "Claude(Anthropic) 호환", gemini: "Gemini 호환" };
let read = null; // 붙여 넣은 코드에서 읽은 내용
$("customCode").addEventListener("input", () => {
  read = null;
  try {
    const code = $("customCode").value;
    if (code.trim()) read = parseCode(code);
    // 키를 보내기 전에 어디로 보내는지 보여 준다.
    $("customRead").textContent = read ? [
      `키와 대사를 보낼 곳: ${new URL(read.spec.url).host}`, KINDS[read.spec.route], read.spec.model && `모델 ${read.spec.model}`, read.key && "코드에 적힌 키를 씁니다",
    ].filter(Boolean).join(" · ") : "";
  } catch (error) {
    $("customRead").textContent = error instanceof CodeError ? error.message : "코드를 읽을 수 없습니다.";
  }
  $("customKey").placeholder = read?.key ? "코드에 있음" : "키 붙여넣기";
  $("customAdd").disabled = !read;
});
$("customAdd").addEventListener("click", async () => {
  const { spec, key: written } = read, key = $("customKey").value.trim() || written;
  if (!key) { $("customStatus").textContent = "API 키를 붙여 넣어 주세요."; return $("customKey").focus(); }
  // Safari의 접속 허용은 누른 직후에만 물을 수 있어 가장 먼저 부른다.
  const allowed = browser.permissions.request({ origins: [`${new URL(spec.url).origin}/*`] }).catch(() => false);
  $("customAdd").disabled = true;
  $("customStatus").textContent = "모델 목록을 받는 중…";
  try {
    if (!(await allowed)) throw new Error(`${new URL(spec.url).host} 접속을 허용해야 연결할 수 있습니다.`);
    const added = await ask({ type: "addCustom", spec, key });
    settings = await readSettings(browser.storage.local);
    catalogs[added.id] = await ask({ type: "models", provider: added.id });
    await change("translationProvider", added.id);
    await change("translationModel", added.model);
    if (!settings.provider) {
      await change("provider", added.id);
      await change("visionModel", added.model);
    }
    $("customCode").value = $("customKey").value = $("customRead").textContent = "";
    read = null;
    $("customKey").placeholder = "키 붙여넣기";
    $("customStatus").textContent = [`${PROVIDERS[added.id].name}을(를) 연결하고 번역 연결로 골랐습니다. 지금은 코드에 있던 ${added.model}을(를) 씁니다.`, added.count && `모델 ${added.count}개를 불러왔습니다. 다른 모델은 위의 ‘번역 모델’에서 고르세요.`, added.note].filter(Boolean).join(" ");
  } catch (error) {
    $("customStatus").textContent = error.message;
  }
  $("customAdd").disabled = !read;
});
async function removeCustom(id, name) {
  try {
    await ask({ type: "deleteCustom", provider: id });
    delete catalogs[id];
    fresh.delete(id);
    settings = await readSettings(browser.storage.local);
    await browser.storage.local.set({ settings });
    render();
    loadModels();
    showKeys();
    $("customStatus").textContent = `${name} 연결과 키를 삭제했습니다.`;
  } catch (error) {
    $("customStatus").textContent = error.message;
  }
}

render();
showWork();
showKeys();
loadModels();
showSpent();
ask({ type: "warm" }).catch(() => {});
