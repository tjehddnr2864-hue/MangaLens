// 번호를 붙인 이미지를 Vision 모델에 보내 글자와 종류를 받는다.
import { LEVELS, costOf } from "./models.js";
import { jsonObjects } from "./jsonl.js";
import { buildRequest, readResponse, send } from "./request.js";

const KINDS = ["speech", "monologue", "sfx", "sign", "none"];
export const TRANSLATED_KINDS = ["speech", "monologue"];

/** language가 "auto"면 원문이 어느 언어든 그대로 옮겨 적게 한다. */
export function visionPrompt(numbers, language = "ja") {
  const auto = language === "auto";
  return `This image shows numbered text regions from a ${auto ? "comic" : "Japanese manga"} page. Each region is outlined in red with its number on a red label.

For every one of these regions: ${numbers.join(", ")}
transcribe the ${auto ? "text inside it in its original language" : "Japanese text inside it"} and classify it.

kind must be one of:
- "speech": dialogue, including small handwritten remarks
- "monologue": thoughts, narration, captions, or any sentence-like text outside a bubble
- "sfx": sound effects or mimetic words drawn as part of the art
- "sign": text on objects, screens, products, page numbers
- "none": no text
If you are unsure between dialogue and something else, choose "speech" or "monologue".

Transcription rules:
- ${auto ? "Text may be horizontal or vertical. Read vertical columns" : "Text is usually vertical: read columns"} top to bottom, from right to left.
- Copy exactly what is printed, including … ー 〜 ！ ？ and small kana. Do not correct, complete or translate it.
- Leave out furigana (tiny kana beside kanji). Join all columns into one line${auto ? ", keeping the spaces between words" : ""}.
- Ignore text that is cut off at the edge of a region and belongs to a neighbouring one.

Output one JSON object per line and nothing else:
{"n":1,"kind":"speech","text":"…"}`;
}

/** 이미 한국어인 글은 번역하지 않는다. */
const korean = (text) => {
  const letters = text.match(/\p{L}/gu) ?? [];
  return letters.length > 0 && letters.filter((c) => /[\uac00-\ud7a3]/.test(c)).length > letters.length / 2;
};

/** 한 줄에 JSON 하나인 답을 읽는다. 코드 블록 표시나 배열로 감싼 답도 받아 준다. */
export function parseVision(text, numbers) {
  const wanted = new Set(numbers), results = new Map();
  for (const item of jsonObjects(text).items) {
    const n = Number(item.n);
    if (!wanted.has(n) || results.has(n) || !KINDS.includes(item.kind) || typeof item.text !== "string") continue;
    const source = item.text.replace(/\s*\n\s*/g, "").trim();
    // 글자가 있다고 해 놓고 비워 둔 답은 읽기 실패로 본다.
    if (!source && item.kind !== "none") continue;
    results.set(n, { kind: item.kind, source });
  }
  return results;
}

/**
 * 영역을 읽는다. 답이 빠진 번호만 추론을 한 단계 올려 한 번 더 묻는다.
 * 돌려주는 값: { results: Map<번호, {kind, source}>, missing: 번호[], calls: 호출 기록[] }
 */
export async function readRegions({ provider, key, model, level = "fast", image, numbers, language = "ja", mediaResolution, spend, options = {} }) {
  if (!model || typeof model !== "object") throw new Error(`모르는 Vision 모델입니다: ${model}`);
  const results = new Map(), calls = [];
  let missing = [...numbers], step = LEVELS.indexOf(level);
  for (let attempt = 0; attempt < 2 && missing.length; attempt += 1) {
    const request = buildRequest({ provider, key, model, level: LEVELS[Math.min(step + attempt, 2)], prompt: visionPrompt(missing, language), image, mediaResolution });
    const started = Date.now();
    const answer = readResponse(model.route, await send(request, options));
    spend?.add(model, costOf(model, answer.usage));
    calls.push({ model: answer.model, stop: answer.stop, usage: answer.usage, ms: Date.now() - started });
    for (const [n, result] of parseVision(answer.text, missing)) results.set(n, result);
    missing = missing.filter((n) => !results.has(n));
  }
  return { results, missing, calls };
}

/**
 * 기기 OCR 결과에 Vision의 답을 합친다. 번역할지는 translate로 표시한다.
 * Vision이 답하지 못한 영역은 기기 결과를 쓰고 uncertain을 남긴다. 조용히 버리지 않는다.
 */
export function mergeVision(regions, results) {
  return regions.flatMap((region) => {
    const answer = results.get(region.order);
    if (answer) {
      // 말풍선 안의 의성어는 기본으로 번역한다.
      const inBubble = region.detectorClass === "text_bubble" && answer.kind === "sfx";
      const kind = inBubble ? "speech" : answer.kind;
      return [{ ...region, kind, source: answer.source, translate: TRANSLATED_KINDS.includes(kind) && !korean(answer.source), uncertain: false }];
    }
    if (region.weak) return [];
    const kind = region.kind === "undetermined" ? "monologue" : region.kind;
    return [{ ...region, kind, translate: region.source !== "" && !korean(region.source), uncertain: region.needsVision }];
  });
}
