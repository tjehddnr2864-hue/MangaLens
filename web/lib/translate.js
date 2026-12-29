// 한 쪽의 대사를 번역한다. 완성된 대사부터 알리고, 실패한 대사만 다시 묻거나 다음 모델로 넘긴다.
import { jsonObjects } from "./jsonl.js";
import { costOf, providerOf } from "./models.js";
import { ApiError, buildTextRequest, readStream, send } from "./request.js";

export const TRANSLATION_SYSTEM = `You translate Japanese manga into Korean for a reader who sees your text inside the speech bubbles.

- Write the way Korean comics sound: natural spoken Korean, not word-for-word. Keep each character's tone, level of politeness, and roughness, including insults and violent lines.
- Use the whole page and the previous lines to work out who is speaking and what is left unsaid. Keep names, forms of address and politeness consistent. Follow the glossary exactly.
- Bubbles are small. Prefer the shorter of two equally good translations. Never add explanations, notes or the original text.
- Keep … ! ? and drawn-out sounds where they carry feeling. Write everything in Hangul; no Japanese characters may remain.
- The source comes from OCR. If a character is obviously misread, translate what was clearly meant.
- If the page sexualizes anyone who is, or is presented as, a minor, output only {"stop":"minor"}.

Output one JSON object per line, in the order asked, and nothing else:
{"n":1,"ko":"…"}`;

const AUTO_SYSTEM = TRANSLATION_SYSTEM
  .replace("You translate Japanese manga into Korean", "You translate comics into Korean. The source may be Japanese, Chinese, English or another language; work it out from the text. You write")
  .replace("no Japanese characters may remain", "no Japanese or Chinese characters may remain");

/** 원문 언어 설정에 맞는 지시문. 일본어 고정은 실측에 쓴 문장 그대로다. */
export const translationSystem = (language) => (language === "auto" ? AUTO_SYSTEM : TRANSLATION_SYSTEM);

/** lines: [{n, kind, text, ko?}] (ko는 이미 번역한 대사), ask: 번역할 번호, previous: [{ja, ko}], glossary: { names: [{ja, ko}], notes: "말투 메모" } */
export function translationPrompt(lines, ask, { previous = [], glossary = {} } = {}) {
  const done = lines.some((line) => line.ko) ? "Lines that already have \"ko\" are finished; keep names and tone consistent with them.\n" : "";
  const block = (title, rows) => (rows.length ? `${title}\n${rows.map((row) => JSON.stringify(row)).join("\n")}\n\n` : "");
  return block("Glossary:", glossary.names ?? []) + (glossary.notes ? `Notes from the reader about characters and tone:\n${glossary.notes}\n\n` : "") + block("Previous lines, for context only:", previous.slice(-5)) +
    block("This page, in reading order:", lines) + done + `Translate these numbers: ${ask.join(", ")}`;
}

const letters = (text) => /[\p{L}\p{N}]/u.test(text);
// 길게 끄는 표시(ー)는 한국어 만화에도 쓰이므로 일본어로 보지 않는다.
const japanese = (text) => /[\u3041-\u3096\u30a1-\u30fa]/.test(text);
const refusal = (text) => /번역.{0,12}(수 없|수가 없|못 ?합니다|않습니다)|(can't|cannot|unable to) translate/i.test(text);

/** 번역으로 쓸 수 있는 답인지. 빈 답, 원문이 남은 답, 거절 문구를 거른다. */
export function usable(ko) {
  return typeof ko === "string" && ko.trim() !== "" && !japanese(ko) && !refusal(ko);
}

/** 모델마다 다른 부호 표기를 맞춘다. 만화 대사에는 끝 마침표를 쓰지 않는다. */
export function tidy(ko) {
  return ko.trim().replace(/！/g, "!").replace(/？/g, "?").replace(/[〜～]/g, "~").replace(/\.{3}/g, "…").replace(/(?<!\.)\.$/, "");
}

export const LIMIT_MESSAGE = "오늘의 사용 상한에 닿아 멈췄습니다. 팝업의 비용 항목에서 바꿀 수 있습니다.";

const MINOR = { action: "content", message: "미성년자로 보이는 인물을 성적으로 다룬 내용으로 판단해 이 쪽은 번역하지 않습니다. 2차 모델로도 넘기지 않습니다." };

/** Gemini가 내용 때문에 답을 멈춘 이유들. */
const BLOCKED = /^(SAFETY|PROHIBITED_CONTENT|BLOCKLIST|SPII|RECITATION|OTHER)$/;

/**
 * keys는 서비스별 API 키 { baze, google }다. 키가 없는 서비스의 모델은 건너뛴다.
 * models는 모델 객체나 추천 모델의 id다. spend.allow(서비스)는 하루 상한이 남았는지, spend.add(모델, 비용)는 쓴 비용을 적는다.
 * lines는 문맥으로 보낼 쪽 전체, ask는 그중 번역할 번호(기본은 전부)다.
 * onLine(n, ko, model)은 대사 하나가 완성될 때마다 한 번씩 불린다.
 * 돌려주는 값: { results: Map<n, {ko, model}>, failed: n[], stopped: null | {action, message}, calls }
 * failed에 남은 대사는 원문을 그대로 보여 준다. 취소했을 때만 오류를 던진다.
 */
export async function translatePage({ keys, lines, ask: wanted = lines.map((line) => line.n), language = "ja", models = [], previous, glossary, spend, onLine = () => {}, options = {} }) {
  const results = new Map(), calls = [];
  const accept = (n, ko, model) => { results.set(n, { ko, model }); onLine(n, ko, model); };
  // "……"처럼 부호뿐인 대사는 그대로 쓴다.
  for (const line of lines) if (wanted.includes(line.n) && !letters(line.text)) accept(line.n, line.text, null);
  const pending = () => wanted.filter((n) => !results.has(n));
  let stopped = null;

  for (const [index, model] of models.entries()) {
    if (!model || typeof model !== "object") throw new Error(`모르는 번역 모델입니다: ${model}`);
    const key = keys[providerOf(model)];
    if (!key) continue;
    if (spend && !spend.allow(providerOf(model))) {
      if (index === 0) stopped = { action: "limit", message: LIMIT_MESSAGE };
      if (stopped) break;
      continue;
    }
    // 일부만 빠졌으면 같은 모델에 한 번 더 묻는다. 하나도 못 받았거나 거절했으면 바로 다음 모델로 간다.
    for (let attempt = 0; attempt < 2 && pending().length && !stopped; attempt += 1) {
      const ask = pending(), started = Date.now();
      const call = { asked: model.id, model: null, stop: null, usage: null, firstMs: null, ms: 0, got: 0, refused: false };
      calls.push(call);
      let buffer = "", received = 0, request;
      const onText = (text) => {
        received += text.length;
        const parsed = jsonObjects(buffer + text);
        buffer = parsed.rest;
        for (const item of parsed.items) {
          if (item.stop === "minor") stopped = MINOR;
          const n = Number(item.n);
          if (stopped || !ask.includes(n) || results.has(n)) continue;
          if (!usable(item.ko)) { call.refused ||= refusal(String(item.ko)); continue; }
          call.firstMs ??= Date.now() - started;
          call.got += 1;
          accept(n, tidy(item.ko), model.id);
        }
      };
      try {
        request = buildTextRequest({ key, model, system: translationSystem(language), prompt: translationPrompt(lines, ask, { previous, glossary }) });
        const answer = await send(request, { ...options, read: (response) => readStream(model.route, response, onText, options.signal) });
        Object.assign(call, { model: answer.model, stop: answer.stop, usage: answer.usage, ms: Date.now() - started });
      } catch (error) {
        if (!(error instanceof ApiError)) throw error;
        Object.assign(call, { error: error.message, ms: Date.now() - started });
        // 키, 충전, 요청 한도 문제는 모델을 바꿔도 풀리지 않는다.
        if (["key", "credit", "wait"].includes(error.action)) stopped = { action: error.action, message: error.message };
        break;
      } finally {
        // 도중에 취소하거나 끊긴 답은 사용량이 오지 않으므로 글자 수로 어림한다.
        const usage = call.usage?.input ? call.usage : received ? { input: JSON.stringify(request.body).length / 2, output: received / 1.5 } : null;
        if (usage) spend?.add(model, costOf(model, usage));
      }
      if (call.got === 0 || call.refused || call.stop === "refusal" || call.stop === "content_filter" || BLOCKED.test(call.stop)) break;
    }
    if (stopped || !pending().length) break;
  }
  return { results, failed: pending(), stopped, calls };
}

/** 최소 글자 크기로도 말풍선에 안 들어가는 번역을 한 번만 줄여 본다. items: [{n, text, ko, max}]. 실패하면 빈 Map. */
export async function shorten({ key, items, model, spend, options = {} }) {
  const results = new Map();
  let text = "";
  const system = `Each Korean comic line below does not fit its speech bubble. Rewrite it in Korean so it has at most "max" characters including spaces, keeping the core meaning and tone. Output one JSON object per line and nothing else: {"n":1,"ko":"…"}`;
  const request = buildTextRequest({ key, model, system, prompt: items.map((item) => JSON.stringify(item)).join("\n"), maxTokens: 1000 });
  try {
    const answer = await send(request, { ...options, read: (response) => readStream(model.route, response, (part) => { text += part; }, options.signal) });
    spend?.add(model, costOf(model, answer.usage));
  } catch (error) {
    if (!(error instanceof ApiError)) throw error;
  }
  for (const { n, ko } of jsonObjects(text).items) {
    const item = items.find((i) => i.n === Number(n));
    if (item && usable(ko) && tidy(ko).length < item.ko.length) results.set(item.n, tidy(ko));
  }
  return results;
}
