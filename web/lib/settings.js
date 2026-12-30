// 사용자 설정. storage.local에 저장한다. API 키는 여기에 두지 않는다(Keychain).
import { LEVELS, PROVIDERS, fits, recommended, useCustoms } from "./models.js";

export const DEFAULTS = {
  language: "ja", // "ja": 일본어 고정, "auto": 자동 인식
  reader: "device", // "device": Apple OCR만 (권장), "hybrid": Apple OCR + 불확실한 글자만 클라우드, "cloud": 모두 클라우드
  provider: "", // 클라우드 Vision 연결
  visionModel: "",
  level: "fast",
  area: "regions", // "regions": 글자 영역만, "page": 쪽 전체
  resize: "original", // "original", "75%", "1536px"
  translationProvider: "", // 번역 연결
  translationModel: "",
  fallbackProvider: "", // 2차 번역 연결
  fallbackModel: "none", // 거절된 대사를 넘길 모델. "none"이면 원문 그대로 둔다.
  light: "auto", // "auto", "on", "off"
  dailyUsd: 0, // 하루 상한(달러). 0이면 없음
  autoSites: [],
};

const CHOICES = {
  language: ["ja", "auto"], reader: ["hybrid", "cloud", "device"], level: LEVELS,
  area: ["regions", "page"], light: ["auto", "on", "off"],
};

export const validResize = (value) => value === "original" || /^([1-9]\d?|100)%$/.test(value) || /^[1-9]\d{2,4}px$/.test(value);

/** 저장된 값에서 모르는 값을 기본값으로 되돌린다. 연결된 업체가 지워져도 멈추지 않게 한다. */
export function normalize(saved = {}) {
  const settings = { ...DEFAULTS, ...saved };
  for (const [name, choices] of Object.entries(CHOICES)) if (!choices.includes(settings[name])) settings[name] = DEFAULTS[name];
  for (const name of ["provider", "translationProvider", "fallbackProvider"]) {
    if (!settings[name] || !Object.hasOwn(PROVIDERS, settings[name])) {
      settings[name] = "";
      if (name === "provider") settings.visionModel = "";
      if (name === "translationProvider") settings.translationModel = "";
      if (name === "fallbackProvider") settings.fallbackModel = "none";
    }
  }
  for (const [name, provider, use] of [["visionModel", settings.provider, "vision"], ["translationModel", settings.translationProvider, "translation"], ["fallbackModel", settings.fallbackProvider, "fallback"]]) {
    if (name === "fallbackModel") {
      if (!provider || !fits(provider, settings[name])) settings[name] = "none";
      continue;
    }
    if (!provider) {
      settings[name] = "";
      continue;
    }
    if (!fits(provider, settings[name])) settings[name] = recommended(provider, use)[0].id;
  }
  settings.dailyUsd = Math.max(0, Number(settings.dailyUsd) || 0);
  if (!validResize(settings.resize)) settings.resize = DEFAULTS.resize;
  if (!Array.isArray(settings.autoSites)) settings.autoSites = [];
  return settings;
}

/** 미리 처리할 쪽 수, 동시에 처리할 쪽 수, 지운 조각을 메모리에 남겨 둘 앞뒤 쪽 수, 네이티브 코어 수. */
export function pace(settings, device) {
  const light = settings.light === "on" || (settings.light === "auto" && (device.phone || device.memoryGB <= 8));
  if (device.phone) {
    return light
      ? { light: true, ahead: 1, parallel: 1, keep: 2, cores: 1 }
      : { light: false, ahead: 1, parallel: 2, keep: 4, cores: 1 };
  }
  return light
    ? { light: true, ahead: 1, parallel: 1, keep: 2, cores: 1 }
    : { light: false, ahead: 2, parallel: 3, keep: 12, cores: 2 };
}

/** 저장된 설정을 읽는다. 연결한 업체를 먼저 올려야 그 업체를 고른 설정이 남는다. */
export async function readSettings(storage) {
  useCustoms((await storage.get("customs")).customs);
  return normalize((await storage.get("settings")).settings);
}
