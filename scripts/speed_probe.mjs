// Baze의 모델이 느린 까닭을 찾는다. 만화 한 쪽의 대사를 추론 끄는 방법만 바꿔 동시에 보내고 시간을 잰다. 길어도 40초쯤 걸린다.
// 실행: node scripts/speed_probe.mjs [--models id,id]
import { readFile, writeFile } from "node:fs/promises";
import path from "node:path";
import { findModel } from "../web/lib/models.js";
import { buildTextRequest } from "../web/lib/request.js";
import { translationPrompt, translationSystem } from "../web/lib/translate.js";
import { askKey } from "./lib/key.mjs";

const LIMIT = 40_000;
const args = process.argv.slice(2), at = args.indexOf("--models");
const slow = at >= 0 ? args[at + 1].split(",") : ["deepseek-v4.1-flash", "deepseek-v4-pro"];
const WAYS = {
  "reasoning_effort none": { reasoning_effort: "none" },
  "reasoning_effort low": { reasoning_effort: "low" },
  "thinking disabled": { thinking: { type: "disabled" } },
  "enable_thinking false": { enable_thinking: false },
  "아무 값도 안 보냄": {},
};
const root = path.resolve(import.meta.dirname, "..");
const lines = JSON.parse(await readFile(path.join(root, "samples/real/p1.truth.json"), "utf8")).filter((t) => t.kind !== "aside").map((t, i) => ({ n: i + 1, kind: t.kind, text: t.text }));
const tries = [["gpt-6-luna", "reasoning_effort none"], ["grok-4-1-fast", "reasoning_effort none"], ...slow.flatMap((id) => Object.keys(WAYS).map((way) => [id, way]))];
const key = await askKey();
console.log(`${tries.length}가지를 동시에 보냅니다. 끝나는 대로 표시하며, ${LIMIT / 1000}초가 지나면 멈춥니다.\n`);

async function measure([id, way]) {
  const { url, headers, body } = buildTextRequest({ key, model: { ...findModel("baze", id, "translation"), levels: [null] }, system: translationSystem("ja"), prompt: translationPrompt(lines, lines.map((l) => l.n)) });
  const started = Date.now(), since = () => Date.now() - started;
  const result = { id, way, status: null, model: null, headersMs: null, firstMs: null, ms: null, thought: 0, text: "", usage: null, error: null };
  try {
    const response = await fetch(process.env.BAZE_BASE ? url.replace("https://api.baze.co/v1/gateway", process.env.BAZE_BASE) : url, {
      method: "POST", headers, body: JSON.stringify({ ...body, max_tokens: 2000, ...WAYS[way] }), signal: AbortSignal.timeout(LIMIT),
    });
    Object.assign(result, { status: response.status, headersMs: since() });
    if (!response.ok) result.error = (await response.text()).slice(0, 300);
    else {
      const decoder = new TextDecoder();
      let rest = "";
      for await (const chunk of response.body) {
        const rows = (rest + decoder.decode(chunk, { stream: true })).split(/\r?\n/);
        rest = rows.pop();
        for (const row of rows) {
          let event;
          try { event = JSON.parse(row.replace(/^data:\s*/, "")); } catch { continue; }
          const delta = event.choices?.[0]?.delta ?? {};
          result.model = event.model ?? result.model;
          result.usage = event.usage ?? result.usage;
          result.thought += (delta.reasoning_content ?? delta.reasoning ?? "").length;
          if (delta.content) { result.firstMs ??= since(); result.text += delta.content; }
        }
      }
    }
  } catch (error) {
    result.error = error.name === "TimeoutError" ? `${LIMIT / 1000}초 안에 끝나지 않음` : String(error.message);
  }
  result.ms = since();
  const s = (ms) => (ms === null ? "없음" : `${(ms / 1000).toFixed(1)}초`), tokens = result.usage?.completion_tokens_details?.reasoning_tokens;
  console.log(`${id} | ${way}\n  ${result.error ? `실패(${result.status ?? "응답 없음"}): ${result.error}\n  ` : ""}첫 대사 ${s(result.firstMs)}, 끝 ${s(result.ms)}, 추론 ${tokens ?? "?"}토큰(보인 글자 ${result.thought}), 대사 ${(result.text.match(/"ko"/g) ?? []).length}/${lines.length}, 답한 모델 ${result.model ?? "모름"}`);
  return result;
}
const results = await Promise.all(tries.map(measure));
await writeFile(path.join(root, "out/speed_probe.json"), JSON.stringify(results, null, 2));
console.log("\n결과를 out/speed_probe.json에 저장했습니다. API 키는 들어 있지 않습니다.");
