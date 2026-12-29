// 2단계 확인용: Vision 모델들이 같은 만화를 얼마나 정확하고 빠르게 읽는지 비교한다.
// 실행: node scripts/vision_bench.mjs [--mode needed|all|page] [--models id,id]
// 먼저 mangacli samples/real --out out/vision-<mode> --sheet <mode>로 이미지를 만들어 둔다.
import { readdir, readFile, writeFile } from "node:fs/promises";
import path from "node:path";
import { VISION_MODELS } from "../web/lib/models.js";
import { mergeVision, readRegions } from "../web/lib/vision.js";
import { askKey } from "./lib/key.mjs";

const root = path.resolve(import.meta.dirname, "..");
const args = process.argv.slice(2);
const option = (name, fallback) => (args.includes(name) ? args[args.indexOf(name) + 1] : fallback);
const mode = option("--mode", "needed");
const gateway = process.env.BAZE_BASE;
const load = async (file) => JSON.parse(await readFile(file, "utf8"));

const normalize = (text) => text.normalize("NFKC").replace(/[\s・·•.。、,…‥|\\:]/g, "").replace(/[~〜]+/g, "~");
const area = (b) => (b[2] - b[0]) * (b[3] - b[1]);
const overlap = (a, b) => Math.max(0, Math.min(a[2], b[2]) - Math.max(a[0], b[0])) * Math.max(0, Math.min(a[3], b[3]) - Math.max(a[1], b[1]));

function score(regions, truths) {
  const s = { lines: 0, kept: 0, right: 0, asides: 0, asidesKept: 0, extra: 0, wrong: [] };
  const used = new Set();
  for (const truth of truths) {
    const free = regions.filter((r) => !used.has(r.id));
    const match = free.sort((a, b) => overlap(b.textBox, truth.box) - overlap(a.textBox, truth.box))[0];
    const hit = match && overlap(match.textBox, truth.box) > area(truth.box) * 0.5 ? match : null;
    if (hit) used.add(hit.id);
    if (!normalize(truth.text)) continue; // "……"뿐인 말풍선은 번역할 것이 없다.
    const kept = Boolean(hit?.translate);
    if (truth.kind === "aside") { s.asides += 1; s.asidesKept += kept; continue; }
    s.lines += 1;
    s.kept += kept;
    const right = kept && normalize(hit.source) === normalize(truth.text);
    s.right += right;
    if (!right) s.wrong.push({ 정답: truth.text, 답: hit?.source ?? null, 종류: hit?.kind ?? "놓침" });
  }
  s.extra = regions.filter((r) => r.translate && !used.has(r.id) && normalize(r.source)).length;
  return s;
}

const folder = path.join(root, "out", `vision-${mode}`);
const names = (await readdir(folder)).filter((f) => f.endsWith(".sheet.json")).map((f) => f.replace(".sheet.json", "")).sort();
const pages = await Promise.all(names.map(async (name) => ({
  name,
  regions: (await load(path.join(folder, `${name}.json`))).regions,
  numbers: Object.keys((await load(path.join(folder, `${name}.sheet.json`))).regions).map(Number).sort((a, b) => a - b),
  image: { mime: "image/jpeg", base64: (await readFile(path.join(folder, `${name}.sheet.jpg`))).toString("base64") },
  truth: await load(path.join(root, "samples/real", `${name}.truth.json`)),
})));

const only = option("--models", "")?.split(",").filter(Boolean);
const variants = VISION_MODELS.filter((m) => !only.length || only.includes(m.id)).map((m) => ({ label: m.name, model: m.id, media: m.media }));
if (!only.length) variants.splice(1, 0, { label: "Gemini Helium (이미지 high)", model: "gemini-helium", media: "high" });

const prices = (await load(path.join(root, "baze_probe_result.json")).catch(() => ({})))["모델"] ?? {};
const key = await askKey();
const fetchTo = gateway ? (url, init) => fetch(url.replace("https://api.baze.co/v1/gateway", gateway), init) : fetch;
console.log(`${pages.length}쪽을 설정 ${variants.length}개로 읽습니다. (요청 약 ${pages.length * variants.length}건)`);

const report = { mode, results: [] };
const deviceOnly = pages.map((p) => score(mergeVision(p.regions, new Map()), p.truth));
const sum = (list, field) => list.reduce((total, item) => total + item[field], 0);
const row = (label, s, more) => console.log(`${label}\n  대사 ${sum(s, "kept")}/${sum(s, "lines")} 번역 대상, 글자 정확 ${sum(s, "right")}, 혼잣말 ${sum(s, "asidesKept")}/${sum(s, "asides")}, 잘못 번역할 효과음 등 ${sum(s, "extra")}${more}`);
console.log("");
row("기기 OCR만", deviceOnly, "");

for (const variant of variants) {
  const outcomes = [];
  // 한 모델에 동시에 네 쪽까지. 분당 300건 한도보다 훨씬 적다.
  const queue = [...pages];
  await Promise.all(Array.from({ length: 4 }, async () => {
    for (let page = queue.shift(); page; page = queue.shift()) {
      try {
        const answer = await readRegions({ provider: "baze", key, model: variant.model, image: page.image, numbers: page.numbers, mediaResolution: variant.media, options: { fetch: fetchTo } });
        outcomes.push({ page: page.name, ...score(mergeVision(page.regions, answer.results), page.truth), missing: answer.missing.length, calls: answer.calls });
      } catch (error) {
        outcomes.push({ page: page.name, error: error.message, status: error.status });
      }
    }
  }));
  const good = outcomes.filter((o) => !o.error), calls = good.flatMap((o) => o.calls);
  report.results.push({ ...variant, outcomes: outcomes.sort((a, b) => a.page.localeCompare(b.page)) });
  if (!good.length) { console.log(`${variant.label}\n  실패: ${outcomes[0].error}`); continue; }
  const price = prices[variant.model]?.pricing;
  const total = (field) => calls.reduce((n, c) => n + (c.usage[field] ?? 0), 0);
  const cost = price ? (total("input") * price.input + total("output") * price.output) / 1e6 / good.length : null;
  const times = good.map((o) => sum(o.calls, "ms")).sort((a, b) => a - b);
  row(variant.label, good, `\n  쪽당 ${(times[Math.floor(times.length / 2)] / 1000).toFixed(1)}초(가장 느린 쪽 ${(times.at(-1) / 1000).toFixed(1)}초), 추론 토큰 ${total("reasoning")}, 쪽당 ${cost === null ? "비용 모름" : `$${cost.toFixed(5)}`}, 답 없는 영역 ${sum(good, "missing")}${good.length < pages.length ? `, 실패한 쪽 ${pages.length - good.length}` : ""}`);
}
await writeFile(path.join(root, "vision_bench_result.json"), JSON.stringify(report, null, 2));
console.log("\n결과를 vision_bench_result.json에 저장했습니다. API 키는 들어 있지 않습니다.");
