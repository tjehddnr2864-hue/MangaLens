import { cleanCustom, toProvider } from "./custom.js";

// 연결된 API 업체 목록. 사용자가 요청 코드(cURL, Python, JavaScript)와 키로 추가한 업체만 올라간다.
export const PROVIDERS = {};

/** 직접 연결한 업체를 PROVIDERS에 올린다. 저장소에서 읽을 때마다 부른다. */
export function useCustoms(list = []) {
  for (const id of Object.keys(PROVIDERS)) delete PROVIDERS[id];
  for (const spec of Array.isArray(list) ? list.map(cleanCustom).filter(Boolean) : []) if (spec.model) PROVIDERS[spec.id] = toProvider(spec);
}

/** 서비스의 대표 모델. 직접 연결한 업체는 처음 코드에 있던 모델 하나를 맨 위에 둔다. */
export const recommended = (provider, _use) => {
  const target = PROVIDERS[provider];
  if (!target) return [];
  return [generic(provider, target.model, null)];
};

export const LEVELS = ["fast", "balanced", "precise"];

export const providerOf = (model) => model.provider;

const isOpenRouter = (model) => {
  try {
    return new URL(PROVIDERS[providerOf(model)]?.base ?? "").hostname.endsWith("openrouter.ai");
  } catch {
    return false;
  }
};

/** 추론 값 하나를 경로에 맞는 요청 조각으로 바꾼다. */
export function reasoning(model, effort) {
  if (effort === null) return {};
  if (model.route === "gemini") return { thinkingConfig: typeof effort === "number" ? { thinkingBudget: effort } : { thinkingLevel: effort } };
  if (model.route === "claude") return effort === "disabled" ? { thinking: { type: "disabled" } } : { output_config: { effort } };
  return isOpenRouter(model) ? { reasoning: { effort } } : { reasoning_effort: effort };
};

const EFFORTS = ["none", "minimal", "low", "medium", "high", "xhigh", "max"];

/** 모델의 요청 방법. 추론은 가장 낮은 값부터 보내고, 모델이 거절하면 다음 값으로 다시 보낸다. */
function generic(provider, id, listed) {
  const target = PROVIDERS[provider];
  const model = { id, name: listed?.name ?? id, provider, route: "openai", recommended: false, generic: true, price: listed?.price };
  const [only] = target?.routes ?? [];
  if (only === "gemini") {
    Object.assign(model, { route: "gemini", media: "high", levels: [["minimal", "low", null], ["low", null], ["medium", null]] });
    if (id.startsWith("gemini-2.")) model.levels = [[0, null], [1024, null], [4096, null]];
  } else if (only === "claude") {
    Object.assign(model, { route: "claude", levels: [["disabled", "low", null], ["low", null], ["medium", null]] });
  } else if (listed?.efforts) {
    const able = EFFORTS.filter((effort) => listed.efforts.includes(effort));
    model.levels = [0, 1, 2].map((step) => (able.length ? [able[Math.min(step, able.length - 1)], null] : [null]));
  } else {
    model.levels = [["none", "minimal", "low", null], ["low", null], ["medium", null]];
  }
  return model;
}

/** 설정에 적힌 모델. catalog는 readCatalog가 돌려준 목록이다. */
export function findModel(provider, id, _use, catalog = []) {
  return generic(provider, id, catalog.find((m) => m.id === id));
}

const CUSTOM_ID = /^[\w.:/@+~-]{1,160}$/;

/** 이 서비스의 모델 이름으로 볼 수 있는지. */
export function fits(provider, id) {
  if (!PROVIDERS[provider]) return false;
  return typeof id === "string" && CUSTOM_ID.test(id) && !["auto", "none"].includes(id);
}

/** 물어볼 모델 순서. fallback이 "none"이면 거절된 대사는 원문으로 남긴다. */
export function translationOrder(settings, catalogs = {}) {
  const { translationProvider: first, translationModel, fallbackProvider: second, fallbackModel } = settings;
  if (!first || !PROVIDERS[first] || !translationModel) return [];
  const main = findModel(first, translationModel, "translation", catalogs[first]);
  if (fallbackModel === "none" || fallbackModel === "auto" || !second || !PROVIDERS[second] || !fallbackModel) return [main];
  const next = findModel(second, fallbackModel, "fallback", catalogs[second]);
  return [main, next].filter((m, i, all) => all.findIndex((o) => o.id === m.id && providerOf(o) === providerOf(m)) === i);
}

/** 모델 목록에서 읽은 100만 토큰당 [입력, 출력] 달러 요금. 없으면 null. */
export function priceOf(model) {
  return model?.price ?? null;
}

/** 호출 하나의 비용(달러). 직접 연결한 업체의 요금표가 목록에 없으면 null이다. */
export function costOf(model, usage) {
  const price = priceOf(model);
  if (!price || !usage) return null;
  const output = usage.output + (/^grok-/.test(model.id) ? usage.reasoning ?? 0 : 0);
  return (usage.input * price[0] + output * price[1]) / 1e6;
}

const NOT_CHAT = /image|audio|tts|embed|live|robotics|computer-use|transcri|realtime|veo|imagen|lyria|aqa/i;
const UNCENSORED_DEEPSEEK = /(uncensored|abliterated|unaligned|dealign|무검열)/i;
const RECOMMENDED_RULES = [
  (t) => /deepseek/i.test(t) && /flash/i.test(t) && !UNCENSORED_DEEPSEEK.test(t), // 0: DeepSeek Flash
  (t) => /deepseek/i.test(t) && /flash/i.test(t) && UNCENSORED_DEEPSEEK.test(t),  // 1: DeepSeek Flash Uncensored
  (t) => /gpt[-_.\s]*6(?:[._-]\d+)?[-_.\s]*luna/i.test(t),                       // 2: GPT 6-Luna
  (t) => /claude[-_.\s]*(?:haiku[-_.\s]*5[._-]?5|5[._-]?5[-_.\s]*haiku)/i.test(t), // 3: Claude Haiku 5.5
  (t) => /grok[-_.\s]*4[._-]?1[-_.\s]*fast/i.test(t),                            // 4: Grok 4.1-fast
  (t) => /gemini[-_.\s]*3(?:[._-]\d+)?[-_.\s]*flash/i.test(t),                   // 5: Gemini 3 Flash 라인업
  (t) => /gemma[-_.\s]*4(?:\b|[-_.\s])/i.test(t),                                // 6: Gemma 4
];

export function isUncensoredDeepSeek(model) {
  const text = `${model?.id ?? ""} ${model?.name ?? ""}`;
  return /deepseek/i.test(text) && UNCENSORED_DEEPSEEK.test(text);
}

/** 추천 번역 모델 라인업 순위(0~6). 해당하지 않으면 -1. */
export function recommendedRank(model) {
  const text = `${model?.id ?? ""} ${model?.name ?? ""}`;
  return RECOMMENDED_RULES.findIndex((rule) => rule(text));
}

/** 비공식 API의 여러 DeepSeek 무검열 버전이나 동명 모델을 구분할 수 있는 표시 이름을 만든다. */
export function formatModelLabel(model, catalog = []) {
  const id = String(model?.id ?? ""), name = String(model?.name ?? id) || id;
  if (name.toLowerCase() === id.toLowerCase()) return name;
  const dupCount = catalog.filter((m) => String(m?.name ?? m?.id ?? "").toLowerCase() === name.toLowerCase()).length;
  const needsDisambig = isUncensoredDeepSeek(model) || dupCount > 1;
  if (!needsDisambig) return name;
  const makeBase = (m) => {
    const mid = String(m?.id ?? ""), mname = String(m?.name ?? mid) || mid;
    if (mname.toLowerCase() === mid.toLowerCase()) return mname;
    const mp = mid.includes("/") ? mid.slice(0, mid.indexOf("/")) : "";
    if (!mp) return mname;
    if (isUncensoredDeepSeek(m) || !mname.toLowerCase().includes(mp.toLowerCase())) return `[${mp}] ${mname}`;
    return mname;
  };
  let label = makeBase(model);
  // 같은 prefix + name이 둘 이상이면 전체 ID를 덧붙여 완전히 구분한다.
  const sameLabel = catalog.filter((m) => makeBase(m).toLowerCase() === label.toLowerCase()).length;
  if (sameLabel > 1) label = `${label} (${id})`;
  return label;
}

/** 카탈로그에서 추천 번역 모델 라인업만 추려 우선순위 순으로 돌려준다. */
export function pickRecommendedModels(catalog = []) {
  return catalog
    .filter((m) => recommendedRank(m) >= 0)
    .sort((a, b) => recommendedRank(a) - recommendedRank(b) || formatModelLabel(a, catalog).localeCompare(formatModelLabel(b, catalog)));
}

/** 업체마다 조금씩 다른 목록을 [{id, name, group, vision, efforts, price}]로 맞춘다. vision이 null이면 알 수 없다. */
export function readCatalog(_provider, data) {
  const rows = [data, data?.data, data?.models, data?.data?.models].find(Array.isArray) ?? [], found = new Map();
  for (const row of rows) {
    const id = String((typeof row === "string" ? row : row?.id ?? row?.name ?? row?.model) ?? "").replace(/^models\//, "");
    const { input_modalities: takes, output_modalities: gives } = row?.architecture ?? {};
    if (!CUSTOM_ID.test(id) || NOT_CHAT.test(id) || (Array.isArray(gives) && !gives.includes("text"))) continue;
    if (/embed|image|audio|video|speech|rerank|moderation|transcri/i.test(row?.type ?? "") || (row?.supportedGenerationMethods && !row.supportedGenerationMethods.includes("generateContent"))) continue;
    const group = id.includes("/") ? id.split("/")[0] : typeof row?.owned_by === "string" && row.owned_by ? row.owned_by : "기타";
    // 요금은 단위가 분명할 때만 쓴다: 토큰당 달러이거나, 100만 토큰당이라고 적힌 경우.
    const prices = [row?.pricing?.prompt, row?.pricing?.completion].map((n) => (n === null || n === undefined || n === "" ? NaN : Number(n)));
    const scale = /million/i.test(row?.pricing?.unit ?? "") ? 1 : prices.every((n) => n < 0.001) ? 1e6 : NaN, price = prices.map((n) => n * scale);
    const efforts = Array.isArray(row?.reasoning?.supported_efforts) ? row.reasoning.supported_efforts.filter((effort) => effort !== "none" || !row.reasoning.mandatory) : null;
    found.set(id, {
      id, name: String(row?.display_name ?? row?.displayName ?? (row?.id && row?.name) ?? id) || id, group, vision: Array.isArray(takes) ? takes.includes("image") : null,
      ...(efforts ? { efforts } : {}), ...(price.every((n) => Number.isFinite(n) && n >= 0) ? { price } : {}),
    });
  }
  return [...found.values()].sort((a, b) => a.group.localeCompare(b.group) || a.name.localeCompare(b.name));
}
