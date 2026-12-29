// 4단계 확인용: 지운 조각과 번역문을 시험 만화에 얹어 보는 페이지를 만든다.
// 실행: node scripts/make_preview.mjs  (먼저 mangacli samples/real --out out/erase --sheet needed --erase)
import { mkdir, readFile, writeFile } from "node:fs/promises";
import path from "node:path";
import { tidy } from "../web/lib/translate.js";

const root = path.resolve(import.meta.dirname, "..");
const load = async (file) => JSON.parse(await readFile(path.join(root, file), "utf8"));
const overlap = (a, b) => Math.max(0, Math.min(a[2], b[2]) - Math.max(a[0], b[0])) * Math.max(0, Math.min(a[3], b[3]) - Math.max(a[1], b[1]));
const model = process.argv[2] ?? "gpt-6-luna";
const translated = (await load("translate_bench_result.json")).find((r) => r.model === model).outcomes;

const pages = await Promise.all([1, 2, 3, 4, 5, 6, 7].map(async (n) => {
  const page = await load(`out/erase/p${n}.json`), erasures = await load(`out/erase/p${n}.erase.json`);
  const truths = await load(`samples/real/p${n}.truth.json`);
  const lines = [...translated.find((o) => o.page === `p${n}`).lines];
  const items = [];
  for (const region of page.regions) {
    const truth = truths.find((t) => overlap(t.box, region.textBox) > 0.5 * (t.box[2] - t.box[0]) * (t.box[3] - t.box[1]));
    const at = truth ? lines.findIndex((l) => l.text === truth.text) : -1;
    if (at < 0) continue;
    const [line] = lines.splice(at, 1);
    // 부호뿐인 대사는 원본을 그대로 둔다.
    if (!/[\p{L}\p{N}]/u.test(line.ko)) continue;
    items.push({ id: region.id, ko: tidy(line.ko), erasure: erasures.find((e) => e.id === region.id) });
  }
  const image = (await readFile(path.join(root, `samples/real/p${n}.png`))).toString("base64");
  return { name: `p${n}`, width: page.width, height: page.height, image, items };
}));

const strip = (code) => code.replace(/^import .*$/gm, "").replace(/^export /gm, "");
const code = strip(await readFile(path.join(root, "web/lib/layout.js"), "utf8")) + strip(await readFile(path.join(root, "web/lib/overlay.js"), "utf8"));
const html = `<!doctype html><html lang="ko"><meta charset="utf-8"><title>MangaLens 4단계 미리보기</title>
<style>body{margin:0;background:#333;color:#eee;font:15px -apple-system,sans-serif}header{position:sticky;top:0;z-index:9;display:flex;gap:20px;align-items:center;padding:10px 16px;background:#222}
main{display:flex;flex-wrap:wrap;gap:16px;padding:16px;justify-content:center}figure{position:relative;margin:0;width:var(--w,800px)}figure img.page{display:block;width:100%}</style>
<header><label><input type="checkbox" id="on" checked> 번역 보기</label><label>크기 <input type="range" id="size" min="320" max="1280" value="800"></label><span id="info"></span></header><main></main>
<script type="module">${code}
const pages = ${JSON.stringify(pages)};
const main = document.querySelector("main"), size = document.querySelector("#size"), on = document.querySelector("#on");
const hosts = pages.map((page) => {
  const figure = document.createElement("figure"), img = document.createElement("img"), host = document.createElement("div");
  host.style.cssText = "position:absolute;inset:0;container-type:inline-size;pointer-events:none";
  img.className = "page"; img.src = "data:image/png;base64," + page.image; img.alt = page.name;
  figure.id = page.name; figure.append(img, host); main.append(figure);
  const overlay = new Overlay(host);
  page.items.forEach((item) => overlay.lines.set(item.id, item.ko));
  overlay.setErasures({ width: page.width, height: page.height, regions: page.items.map((item) => item.erasure) });
  return overlay;
});
async function draw() {
  document.body.style.setProperty("--w", size.value + "px");
  await Promise.all(hosts.map((overlay) => { overlay.shownWidth = Number(size.value); return overlay.drawAll(); }));
  window.report = pages.map((page, i) => ({ page: page.name, regions: hosts[i].report() }));
  const all = window.report.flatMap((p) => p.regions);
  document.querySelector("#info").textContent = \`\${size.value}px · 대사 \${all.length}개 · 가로 \${all.filter((r) => r.mode === "horizontal").length} · 세로 \${all.filter((r) => r.mode === "vertical").length} · 줄여야 함 \${all.filter((r) => !r.fits).length}\`;
}
size.oninput = draw;
on.onchange = () => hosts.forEach(({ host }) => { host.style.visibility = on.checked ? "" : "hidden"; });
await document.fonts.ready;
draw();
</script></html>`;
await mkdir(path.join(root, "out/preview"), { recursive: true });
await writeFile(path.join(root, "out/preview/index.html"), html);
console.log(`대사 ${pages.reduce((n, p) => n + p.items.length, 0)}개를 얹었습니다: out/preview/index.html`);
