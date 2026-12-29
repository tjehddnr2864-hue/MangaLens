// Baze의 grok-4-1-fast가 어느 요금으로 차감되는지 잰다. 시험 만화의 대사를 번역하고, 앞뒤의 남은 크레딧을 비교한다.
// 실행: node scripts/credit_check.mjs   (재는 동안 다른 곳에서 Baze를 쓰지 않아야 한다)
import { readFile, writeFile } from "node:fs/promises";
import path from "node:path";
import { readCredits } from "../web/lib/request.js";
import { translatePage } from "../web/lib/translate.js";
import { askKey } from "./lib/key.mjs";

const MODEL = "grok-4-1-fast", ROUNDS = 4, AT_ONCE = 4;
// 100만 토큰당 달러 = 1000토큰당 크레딧. [입력, 캐시된 입력, 출력]. 되풀이해서 보낸 앞부분은 캐시 요금으로 싸게 차감된다.
const RATES = { "Grok 4.1 Fast 요금": [0.2, 0.05, 0.5], "Grok 4.3 요금": [1.25, 0.2, 2.5] };

const root = path.resolve(import.meta.dirname, "..");
const gateway = process.env.BAZE_BASE, wait = Number(process.env.WAIT_MS ?? 5000);
const options = gateway ? { fetch: (url, init) => fetch(url.replace("https://api.baze.co/v1/gateway", gateway), init) } : {};
const pages = await Promise.all([1, 2, 3, 4, 5, 6, 7].map(async (n) => JSON.parse(await readFile(path.join(root, `samples/real/p${n}.truth.json`), "utf8"))
  .filter((t) => t.kind !== "aside").map((t, i) => ({ n: i + 1, kind: t.kind, text: t.text }))));
const jobs = Array.from({ length: ROUNDS }, () => pages).flat();
const pause = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

const key = await askKey();
/** 늦게 반영되는 차감까지 기다린다. 연달아 세 번 같으면 그 값을 쓴다. */
async function settled() {
  let last = null, same = 0;
  for (let i = 0; i < 15; i += 1) {
    const { total } = await readCredits(key, options);
    same = total === last ? same + 1 : 0;
    last = total;
    if (same === 2) return { total, stable: true };
    await pause(wait);
  }
  return { total: last, stable: false };
}

console.log("남은 크레딧을 확인하는 중입니다.");
const before = await settled();
if (!before.stable) { console.log("남은 크레딧이 계속 바뀝니다. 다른 곳에서 Baze를 쓰고 있으면 멈추고 다시 실행하세요."); process.exit(1); }
console.log(`시험 만화 ${pages.length}쪽의 대사를 ${ROUNDS}번씩 번역합니다. (요청 약 ${jobs.length}건)`);

const calls = [], first = [];
let next = 0, stopped = null;
await Promise.all(Array.from({ length: AT_ONCE }, async () => {
  while (next < jobs.length && !stopped) {
    const index = next++;
    const answer = await translatePage({ keys: { baze: key }, lines: jobs[index], models: [MODEL], options });
    calls.push(...answer.calls);
    if (index < pages.length) first[index] = jobs[index].map((line) => ({ ja: line.text, ko: answer.results.get(line.n)?.ko ?? null }));
    if (answer.stopped) stopped = answer.stopped.message;
  }
}));
await pause(wait * 2);
const after = await settled();

const counted = calls.filter((c) => c.usage?.input), sum = (pick) => counted.reduce((n, c) => n + pick(c.usage), 0);
const input = sum((u) => u.input), output = sum((u) => u.output + (u.reasoning ?? 0)) /* Grok은 추론 토큰을 따로 적는다 */, used = before.total - after.total;
const told = counted.filter((c) => Number.isFinite(c.usage.cost));
const expected = Object.entries(RATES).map(([name, [i, cached, o]]) => ({ name, least: (input * cached + output * o) / 1000, credits: (input * i + output * o) / 1000 }));

if (stopped) console.log(`오류: ${stopped}`);
for (const message of new Set(calls.map((c) => c.error).filter(Boolean))) console.log(`오류: ${message}`);
console.log(`\n답한 모델: ${[...new Set(counted.map((c) => c.model))].join(", ") || "없음"}`);
console.log(`토큰: 입력 ${input.toLocaleString()}, 출력 ${output.toLocaleString()} (추론 ${sum((u) => u.reasoning ?? 0).toLocaleString()})`);
if (counted.length < calls.length) console.log(`사용량을 모르는 요청이 ${calls.length - counted.length}건 있습니다. 결과가 조금 어긋날 수 있습니다.`);
for (const { name, least, credits } of expected) console.log(`${name}이면: ${least.toFixed(2)}~${credits.toFixed(2)}크레딧`);
if (told.length) console.log(`답에 적힌 차감액: ${told.reduce((n, c) => n + c.usage.cost, 0).toFixed(2)}크레딧 (${told.length}건)`);
console.log(`실제 줄어든 크레딧: ${used.toFixed(2)} (${before.total} → ${after.total})${after.stable ? "" : " 아직 바뀌는 중"}`);

let verdict = "두 요금 어느 쪽과도 맞지 않습니다. 이 결과를 그대로 알려 주세요.";
if (!counted.length) verdict = "번역이 되지 않아 판단할 수 없습니다.";
else if (!after.stable || used <= 0) verdict = "차감이 아직 반영되지 않아 판단할 수 없습니다. 잠시 뒤 다시 실행하세요.";
// 잔액이 정수로만 나올 수 있어 1크레딧까지는 어긋나도 받아들인다.
else verdict = expected.filter((e) => used >= e.least - 1 && used <= e.credits + 1).map((e) => `${e.name}으로 차감됩니다.`).join(" 또는 ") || verdict;
console.log(`\n결론: ${verdict}`);

await writeFile(path.join(root, "out/credit_check.json"), JSON.stringify({ model: MODEL, before, after, used, input, output, expected, verdict, calls, translations: first }, null, 2));
console.log("번역문과 결과를 out/credit_check.json에 저장했습니다. API 키는 들어 있지 않습니다.");
