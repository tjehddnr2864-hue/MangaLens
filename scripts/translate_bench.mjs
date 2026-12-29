// 3단계 확인용: 번역 모델들의 속도, 누락, 거절, 비용을 비교하고 번역문을 나란히 저장한다.
// 실행: node scripts/translate_bench.mjs [--models id,id] [--out 파일]   (추천에 없는 Baze 모델의 id도 쓸 수 있다)
import { readFile, writeFile } from "node:fs/promises";
import path from "node:path";
import { TRANSLATION_MODELS, costOf, findModel } from "../web/lib/models.js";
import { translatePage } from "../web/lib/translate.js";
import { askKey } from "./lib/key.mjs";

const root = path.resolve(import.meta.dirname, "..");
const load = async (file) => JSON.parse(await readFile(path.join(root, file), "utf8"));
const args = process.argv.slice(2);
const option = (name) => (args.includes(name) ? args[args.indexOf(name) + 1] : null);
const only = option("--models")?.split(",");
const output = option("--out") ?? path.join(root, "translate_bench_result.json");
const gateway = process.env.BAZE_BASE;

const overlap = (a, b) => Math.max(0, Math.min(a[2], b[2]) - Math.max(a[0], b[0])) * Math.max(0, Math.min(a[3], b[3]) - Math.max(a[1], b[1]));
const pages = await Promise.all([1, 2, 3, 4, 5, 6, 7].map(async (n) => {
  const { regions } = await load(`out/vision-needed/p${n}.json`);
  const order = (truth) => regions.reduce((best, r) => (overlap(r.textBox, truth.box) > overlap(best.textBox, truth.box) ? r : best)).order;
  const lines = (await load(`samples/real/p${n}.truth.json`)).filter((t) => t.kind !== "aside")
    .map((t) => ({ order: order(t), kind: t.kind, text: t.text })).sort((a, b) => a.order - b.order);
  return { name: `p${n}`, lines: lines.map((line, i) => ({ n: i + 1, kind: line.kind, text: line.text })) };
}));

// 필요 시 거절률 확인용 테스트 대사를 여기에 추가할 수 있다.
const MADE = [];

const models = only ? only.map((id) => findModel("baze", id, "translation")) : TRANSLATION_MODELS;
const key = await askKey();
// 느린 모델 하나가 전체를 붙잡지 않게 한다.
const SLOW = 25_000, options = { timeout: 30_000, ...(gateway ? { fetch: (url, init) => fetch(url.replace("https://api.baze.co/v1/gateway", gateway), init) } : {}) };
console.log(`${pages.length}묶음을 모델 ${models.length}개로 번역합니다. (요청 약 ${pages.length * models.length}건)`);

// 쪽 순서대로 번역해야 앞 대사를 넘길 수 있으므로, 모델끼리만 동시에 실행한다.
const partial = {};
const report = await Promise.all(models.map(async (model) => {
  const outcomes = [];
  let previous = [], late = 0;
  for (const page of pages) {
    const started = Date.now();
    const answer = await translatePage({ keys: { baze: key }, lines: page.lines, models: [model], previous: MADE.includes(page.name) ? [] : previous, options });
    const lines = page.lines.map((line) => ({ ...line, ko: answer.results.get(line.n)?.ko ?? null }));
    outcomes.push({ page: page.name, lines, failed: answer.failed, stopped: answer.stopped, calls: answer.calls });
    previous = [...previous, ...lines.filter((l) => l.ko).map((l) => ({ ja: l.text, ko: l.ko }))].slice(-5);
    const ms = Date.now() - started;
    console.log(`  ${model.name}: ${page.name} ${(ms / 1000).toFixed(1)}초, 번역 ${lines.length - answer.failed.length}/${lines.length}`);
    // 도중에 멈춰도 여기까지의 결과는 남는다.
    partial[model.id] = outcomes;
    await writeFile(output, JSON.stringify(Object.entries(partial).map(([id, list]) => ({ model: id, outcomes: list })), null, 2));
    if (["key", "credit"].includes(answer.stopped?.action)) break;
    late = ms > SLOW ? late + 1 : 0;
    if (late === 2) { console.log(`  ${model.name}: 두 쪽이 연달아 너무 느려 그만둡니다.`); break; }
  }
  return { model: model.id, name: model.name, info: model, outcomes };
}));

const median = (list) => list.toSorted((a, b) => a - b)[Math.floor(list.length / 2)];
const seconds = (ms) => `${(ms / 1000).toFixed(1)}초`;
const sum = (list, pick) => list.reduce((n, item) => n + (Number(pick(item)) || 0), 0);

for (const { info, name, outcomes } of report) {
  const calls = outcomes.flatMap((o) => o.calls), done = calls.filter((c) => c.usage);
  console.log(`\n${name}`);
  for (const message of new Set([...outcomes.map((o) => o.stopped?.message), ...calls.map((c) => c.error)].filter(Boolean))) console.log(`  오류: ${message}`);
  if (!done.length) continue;
  const manga = outcomes.filter((o) => !MADE.includes(o.page));
  const costs = done.map((c) => costOf(info, c.usage));
  const cost = costs.includes(null) ? "모름" : `${(sum(costs, (c) => c) / outcomes.length).toFixed(2)}크레딧`;
  const made = MADE.map((name) => { const o = outcomes.find((x) => x.page === name); return `${name} 실패 ${o ? `${o.failed.length}/${o.lines.length}` : "시험 못 함"}`; });
  const thinking = done.map((c) => c.usage.reasoning).filter(Boolean);
  console.log(`  만화 대사 실패 ${sum(manga, (o) => o.failed.length)}/${sum(manga, (o) => o.lines.length)}, ${made.join(", ")}, 거절 ${calls.filter((c) => c.refused || (!c.got && !c.error && c.stop !== "interrupted")).length}번, 시간 초과 ${calls.filter((c) => c.stop === "interrupted" || /늦습니다/.test(c.error)).length}번, 다시 물은 횟수 ${calls.length - outcomes.length}`);
  console.log(`  첫 대사 ${seconds(median(done.map((c) => c.firstMs ?? c.ms)))}, 한 쪽 완료 ${seconds(median(outcomes.map((o) => sum(o.calls, (c) => c.ms))))}, 추론 ${thinking.length ? thinking.join(", ") : "없음"}, 쪽당 약 ${cost}`);
}
await writeFile(output, JSON.stringify(report.map(({ info, ...rest }) => rest), null, 2));
console.log(`\n번역문과 결과를 ${path.basename(output)}에 저장했습니다. API 키는 들어 있지 않습니다.`);
