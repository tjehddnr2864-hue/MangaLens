import assert from "node:assert/strict";
import { test } from "node:test";
import { layoutText } from "../web/lib/layout.js";

// 한글 0.9em, 공백과 부호 0.3em인 가짜 글꼴
const measure = (text) => [...text].reduce((w, c) => w + (/[\s.,!?…~]/.test(c) ? 0.3 : 0.9), 0);
const box = (w, h) => Array.from({ length: 41 }, (_, i) => [100 + (h * i) / 40, 100, 100 + w]);
const ellipse = (w, h) => Array.from({ length: 59 }, (_, i) => {
  const t = ((i + 1) / 60) * 2 - 1, half = (w / 2) * Math.sqrt(1 - t * t);
  return [100 + ((t + 1) / 2) * h, 100 + w / 2 - half, 100 + w / 2 + half];
});
const lay = (text, spans, extra = {}) => layoutText({ text, spans, glyph: 28, min: 11, measure, ...extra });

/** 모든 글자의 네 모서리가 자리 안에 있는지. */
function inside(placed, spans) {
  const step = spans[1][0] - spans[0][0];
  return placed.lines.every(({ x, y, w, h }) => y >= spans[0][0] - step && y + h <= spans.at(-1)[0] + step
    && spans.filter(([sy]) => sy >= y && sy <= y + h).every(([, l, r]) => x >= l - 0.01 && x + w <= r + 0.01));
}

test("넉넉하면 가로로, 원래 글자 크기에 가깝게 놓는다", () => {
  const r = lay("다행이다", ellipse(200, 200));
  assert.equal(r.mode, "horizontal");
  assert.ok(r.size >= 28 && r.size <= 31);
});

test("좁고 긴 자리는 세로로 놓는다", () => {
  const r = lay("어떻게든 해주세요", box(32, 400));
  assert.equal(r.mode, "vertical");
  assert.equal(r.lines[0].text.replace(/\s/g, "").slice(0, 3), "어떻게");
});

test("여러 모양과 길이에서 글자가 자리를 벗어나거나 사라지지 않는다", () => {
  const texts = ["앗", "네!?", "저희 공장에서 출고 실수가 있었던 것 같아서", "괜히 짜증 내는 건 아니었구나……", "뭐야, 이 상황은!?", "가나다라마바사아자차카타파하가나다라마바사"];
  for (const text of texts) for (const [w, h] of [[60, 60], [90, 240], [150, 200], [240, 120], [36, 300], [300, 300]]) for (const shape of [box, ellipse]) {
    const spans = shape(w, h), r = lay(text, spans);
    if (!r) continue;
    assert.ok(inside(r, spans), `${text} ${w}x${h} ${r.mode}`);
    if (r.fits) assert.equal(r.lines.map((l) => l.text).join("").replace(/\s/g, ""), text.replace(/\s/g, ""));
  }
});

test("어절을 지키고, 부호가 줄 맨 앞에 오지 않는다", () => {
  const r = lay("오늘 납기인 부품 말인데요", box(120, 200));
  assert.ok(r.lines.every((l) => "오늘 납기인 부품 말인데요".split(" ").some((w) => l.text.startsWith(w))));
  for (let w = 40; w < 200; w += 7) {
    const p = lay("가나다라마바사아!? 자차카타……", box(w, 260));
    if (p) assert.ok(p.lines.every((l) => !/^[!?…]/.test(l.text)), `${w} ${JSON.stringify(p.lines.map((l) => l.text))}`);
  }
});

test("최소 크기로도 넘치면 줄이고 알린다", () => {
  const r = lay("도저히 들어갈 수 없을 만큼 아주 긴 번역문입니다 정말로 깁니다", box(40, 40));
  assert.equal(r.fits, false);
  assert.ok(r.lines.at(-1).text.endsWith("…") && r.size >= 11);
  // 휴대폰처럼 원문도 작게 보이는 화면에서는 원문의 70%까지 줄인다.
  assert.ok(lay("다행이다", box(90, 40), { min: 40 }).size <= 31);
});

test("짧은 어절 하나만 남는 줄을 만들지 않는다", () => {
  const r = lay("괜히 짜증 내는 건 아니었구나……", box(150, 110));
  assert.ok(!r.lines.some((l) => l.text === "건"), JSON.stringify(r.lines.map((l) => l.text)));
});
