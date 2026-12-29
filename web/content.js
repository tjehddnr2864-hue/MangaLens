// 자동으로 만든 파일. 고치지 말고 scripts/build_content.mjs를 실행한다.
(() => {
if (globalThis.mangalens) return;
globalThis.mangalens = true;
// web/lib/layout.js
// 번역문을 말풍선 모양에 맞춰 놓는다. 화면 없이도 시험할 수 있도록 글자 폭 재기는 measure로 받는다.
// 좌표는 모두 이미지 px이다.

const LINE_HEIGHT = 1.22;
const COLUMN_GAP = 1.16;
/** 가로 글자 크기가 세로의 이 비율 이상이면 가로를 쓴다. 한국어는 가로가 읽기 편하다. */
const HORIZONTAL_PREFERENCE = 0.5;
/** 어절을 지켰을 때 글자가 이보다 작아지면 어절을 나눈다. */
const KEEP_WORDS = 0.5;

// 줄 맨 앞에 오면 안 되는 부호
const TRAILING = /^[…·.,!?~)\]」』”’ー-]/;

/** 자리의 가로줄 목록에서, 주어진 높이 구간에 들어가는 가장 넓은 폭. */
function widthBetween(rows, top, bottom) {
  let left = -Infinity, right = Infinity, seen = false;
  if (top < rows[0].y - rows.step || bottom > rows.at(-1).y + rows.step) return null;
  for (const row of rows) {
    if (row.y < top - rows.step || row.y > bottom + rows.step) continue;
    seen = true;
    left = Math.max(left, row.left);
    right = Math.min(right, row.right);
  }
  return seen && right > left ? { left, right } : null;
}

/** 주어진 좌우 구간에 들어가는 위아래 범위. 중심에서 이어진 줄만 본다. */
function heightBetween(rows, left, right, middle) {
  const fits = (row) => row.left <= left && row.right >= right;
  const center = rows.reduce((best, row, i) => (Math.abs(row.y - middle) < Math.abs(rows[best].y - middle) ? i : best), 0);
  if (!fits(rows[center])) return null;
  let first = center, last = center;
  while (first > 0 && fits(rows[first - 1])) first -= 1;
  while (last < rows.length - 1 && fits(rows[last + 1])) last += 1;
  return { top: rows[first].y, bottom: rows[last].y };
}

/** 긴 어절을 글자 단위로 끊어 가며 줄로 나눈다. 다 들어가지 않으면 null. */
function wrap(text, widths, size, measure) {
  const lines = [];
  let line = "";
  const width = (s) => measure(s) * size;
  const push = () => { lines.push(line); line = ""; };
  for (const word of text.split(/\s+/).filter(Boolean)) {
    const joined = line ? `${line} ${word}` : word;
    if (lines.length < widths.length && width(joined) <= widths[lines.length]) { line = joined; continue; }
    if (line && width(word) <= (widths[lines.length + 1] ?? 0)) push();
    if (lines.length >= widths.length) return null;
    if (width(word) <= widths[lines.length] && !line) { line = word; continue; }
    let started = !line;
    for (const char of word) {
      const next = started || !line ? line + char : `${line} ${char}`;
      if (width(next) <= widths[lines.length]) { line = next; started = true; continue; }
      if (!line) return null;
      // 부호가 줄 앞에 오지 않도록 앞 글자와 함께 내린다.
      let carry = "";
      if (TRAILING.test(char) && started) {
        const chars = [...line];
        while (chars.length > 1 && TRAILING.test(chars.at(-1))) carry = chars.pop() + carry;
        if (chars.length <= 1) return null;
        carry = chars.pop() + carry;
        line = chars.join("");
      }
      push();
      started = true;
      if (lines.length >= widths.length) return null;
      line = carry + char;
      if (width(line) > widths[lines.length]) return null;
    }
  }
  if (line) push();
  return lines.length <= widths.length ? lines : null;
}

/** 어절을 지키면서 줄 길이가 고르게 나뉘도록 정확히 widths.length줄로 나눈다. 들어가지 않으면 null. */
function balance(text, widths, size, measure) {
  const words = text.split(/\s+/).filter(Boolean), count = widths.length;
  if (words.length < count) return null;
  // cost[i]: 앞의 i개 어절을 지금까지의 줄에 놓았을 때의 빈자리 벌점
  let cost = [0, ...Array(words.length).fill(Infinity)];
  const cuts = [];
  for (const width of widths) {
    const next = Array(words.length + 1).fill(Infinity), cut = [];
    for (let end = 1; end <= words.length; end += 1) for (let start = end - 1; start >= 0; start -= 1) {
      const used = measure(words.slice(start, end).join(" ")) * size;
      if (used > width) break;
      const total = cost[start] + (1 - used / width) ** 2;
      if (total < next[end]) { next[end] = total; cut[end] = start; }
    }
    cost = next;
    cuts.push(cut);
  }
  if (cost[words.length] === Infinity) return null;
  const lines = [];
  for (let line = count - 1, end = words.length; line >= 0; line -= 1) {
    const start = cuts[line][end];
    lines.unshift(words.slice(start, end).join(" "));
    end = start;
  }
  return lines;
}

/** 가로쓰기. 줄 수를 늘려 가며, 글 덩어리를 세로 가운데에 놓았을 때 모두 들어가는지 본다. */
function horizontal(text, rows, size, measure, breakWords) {
  const middle = (rows[0].y + rows.at(-1).y) / 2, room = rows.at(-1).y - rows[0].y + rows.step;
  const pitch = size * LINE_HEIGHT;
  for (let count = 1; (count - 1) * pitch + size <= room; count += 1) {
    const start = middle - (count * pitch) / 2;
    const slots = Array.from({ length: count }, (_, i) => {
      const y = start + i * pitch + (pitch - size) / 2;
      return { y, ...widthBetween(rows, y, y + size) };
    });
    if (slots.some((slot) => slot.left === undefined)) continue;
    const widths = slots.map((s) => s.right - s.left);
    const lines = breakWords ? wrap(text, widths, size, measure) : balance(text, widths, size, measure);
    if (!lines || lines.length !== count) continue;
    // 위아래로 어긋나 보이지 않게, 모두 들어가면 같은 중심선을 쓴다.
    const shared = (rows.center.left + rows.center.right) / 2;
    return lines.map((value, i) => {
      const w = measure(value) * size, { left, right, y } = slots[i];
      const center = Math.min(Math.max(shared, left + w / 2), right - w / 2);
      return { text: value, x: center - w / 2, y, w, h: size };
    });
  }
  return null;
}

/** 세로쓰기에서 글자 하나가 차지하는 높이(글자 크기 1 기준). */
const advance = (char) => (char === " " ? 0.4 : 1);

/** 세로쓰기. 글자를 위에서 아래로, 줄은 오른쪽에서 왼쪽으로 놓는다. */
function vertical(text, rows, size) {
  const { left, right } = rows.center, middle = (rows[0].y + rows.at(-1).y) / 2, pitch = size * COLUMN_GAP;
  const height = (chars) => chars.reduce((sum, c) => sum + advance(c), 0) * size;
  for (let count = 1; (count - 1) * pitch + size <= right - left; count += 1) {
    const start = (left + right) / 2 + (count * pitch) / 2;
    const slots = Array.from({ length: count }, (_, i) => {
      const x = start - (i + 1) * pitch + (pitch - size) / 2;
      return { x, ...heightBetween(rows, x, x + size, middle) };
    });
    if (slots.some((slot) => slot.top === undefined)) continue;
    const columns = [[]];
    for (const char of text.replace(/\s+/g, " ")) {
      if (columns.length > count) break;
      const current = columns.at(-1), slot = slots[columns.length - 1];
      if (height([...current, char]) <= slot.bottom - slot.top + rows.step) { current.push(char); continue; }
      if (char === " ") { columns.push([]); continue; }
      // 부호가 줄 앞에 오지 않도록 앞 글자와 함께 내린다.
      const carry = [char];
      while (TRAILING.test(carry[0]) && current.length > 1) carry.unshift(current.pop());
      columns.push(carry);
    }
    const filled = columns.map((c) => c.join("").trim()).filter(Boolean);
    if (filled.length !== count || columns.length > count) continue;
    return filled.map((value, i) => {
      const h = height([...value]), { x, top, bottom } = slots[i];
      if (h > bottom - top + rows.step) return null;
      return { text: value, x, y: Math.min(Math.max(middle - h / 2, top), Math.max(top, bottom - h)), w: size, h };
    });
  }
  return null;
}

/** 조건을 만족하는 가장 큰 글자 크기를 찾는다. */
function largest(attempt, low, high) {
  let best = null;
  for (let size = Math.floor(high * 2) / 2; size >= low; size -= 0.5) {
    const lines = attempt(size);
    if (lines && lines.every(Boolean)) { best = { size, lines }; break; }
  }
  return best;
}

/**
 * spans: [y, 왼쪽 x, 오른쪽 x] 목록(px), glyph: 원래 글자 크기, min: 읽기 편한 최소 크기(px)
 * 원래 글자가 이미 min보다 작게 보이는 화면(휴대폰)에서는 원래 크기의 70%까지 허용한다. 확대해서 읽는 상황이다.
 * 돌려주는 값: { mode: "horizontal"|"vertical", size, lines: [{text, x, y, w, h}], fits }
 * 최소 크기로도 넘치면 fits가 false이고, 들어가는 만큼만 "…"을 붙여 보여 준다.
 */
function layoutText({ text, spans, glyph, min: comfortable, measure }) {
  const min = Math.min(comfortable, glyph * 0.7);
  if (spans.length < 2) return null;
  const rows = spans.map(([y, left, right]) => ({ y, left, right }));
  rows.step = rows[1].y - rows[0].y;
  const middle = (rows[0].y + rows.at(-1).y) / 2;
  rows.center = rows.reduce((a, b) => (Math.abs(a.y - middle) <= Math.abs(b.y - middle) ? a : b));
  // 원래 글자의 크기를 따라가면 외침과 속삭임의 차이가 그대로 남는다.
  const max = Math.max(min, glyph * 1.1);

  const across = (value, low) => {
    const kept = largest((size) => horizontal(value, rows, size, measure, false), low, max);
    const broken = !kept || kept.size < max ? largest((size) => horizontal(value, rows, size, measure, true), low, max) : null;
    return kept && (!broken || kept.size >= broken.size * KEEP_WORDS) ? kept : broken && { ...broken, broken: true };
  };
  // 한두 자씩 끊긴 가로쓰기는 세로쓰기보다 읽기 어렵다.
  const choppy = (placed) => placed.broken && [...text].length / placed.lines.length < 3;
  const down = (value, low) => largest((size) => vertical(value, rows, size), low, max);

  const h = across(text, min), v = !h || choppy(h) || h.size < max * HORIZONTAL_PREFERENCE ? down(text, min) : null;
  if (h && (!v || (!choppy(h) && h.size >= v.size * HORIZONTAL_PREFERENCE))) return { mode: "horizontal", ...h, fits: true };
  if (v) return { mode: "vertical", ...v, fits: true };

  const chars = [...text];
  for (let length = chars.length - 1; length > 0; length -= 1) {
    const short = `${chars.slice(0, length).join("").trim()}…`, cut = across(short, min) ?? down(short, min);
    if (cut) return { mode: cut.lines[0].h > cut.lines[0].w && cut.lines[0].w === cut.size ? "vertical" : "horizontal", ...cut, fits: false };
  }
  return null;
}

// web/lib/overlay.js
// 원본 이미지 위에 지운 조각과 번역문을 얹는다. 위치와 크기를 모두 비율로 두어 확대하거나 줄여도 어긋나지 않는다.

const FONT = '"Apple SD Gothic Neo", "Noto Sans KR", sans-serif';
const WEIGHT = 700;
const MINIMUM_SCREEN_PX = { mac: 11, phone: 10 };

const STYLE = `
canvas, span { position: absolute; margin: 0; padding: 0; border: 0; max-width: none; }
span { font-family: ${FONT}; font-weight: ${WEIGHT}; line-height: 1; white-space: pre; color: #111; }
span.light { color: #fff; }
span.halo { paint-order: stroke fill; -webkit-text-stroke: 0.22em #fff; }
span.halo.light { -webkit-text-stroke-color: #111; }
span.down { width: 1em; text-align: center; }
span.turn { transform: rotate(90deg); }
`;

let context;
const widths = new Map();
/** 글자 크기 1일 때의 폭. */
function measure(text) {
  if (!widths.has(text)) {
    context ??= document.createElement("canvas").getContext("2d");
    context.font = `${WEIGHT} 100px ${FONT}`;
    widths.set(text, context.measureText(text).width / 100);
  }
  return widths.get(text);
}

/** 사이트의 보안 정책(CSP)에 막히지 않는 방법으로 스타일을 넣는다. */
function addStyle(root, css) {
  try {
    const sheet = new CSSStyleSheet();
    sheet.replaceSync(css);
    root.adoptedStyleSheets = [...root.adoptedStyleSheets, sheet];
  } catch {
    root.append(Object.assign(document.createElement("style"), { textContent: css }));
  }
}

/** base64 PNG를 캔버스로. 이미지 주소를 쓰지 않으므로 사이트의 보안 정책(CSP)에 막히지 않는다. */
async function patchCanvas(base64) {
  const bytes = Uint8Array.from(atob(base64), (c) => c.charCodeAt(0));
  const bitmap = await createImageBitmap(new Blob([bytes], { type: "image/png" }));
  const canvas = Object.assign(document.createElement("canvas"), { width: bitmap.width, height: bitmap.height });
  canvas.getContext("2d").drawImage(bitmap, 0, 0);
  bitmap.close();
  return canvas;
}

/**
 * 이미지 하나 위의 번역. 지운 조각(erasures)과 번역문(lines)은 어느 쪽이 먼저 와도 된다.
 * host: 이미지와 정확히 겹쳐 놓은 요소. onTight(목록): 최소 크기로도 넘친 대사를 알린다.
 */
class Overlay {
  constructor(host, { device = "mac", onTight = () => {} } = {}) {
    Object.assign(this, { host, device, onTight, image: null, erasures: new Map(), lines: new Map(), groups: new Map(), patches: new Map(), shownWidth: 0 });
    this.root = host.attachShadow({ mode: "open" });
    addStyle(this.root, STYLE);
  }

  setErasures({ width, height, regions }) {
    this.image = { width, height };
    for (const region of regions) this.erasures.set(region.id, region);
    return this.drawAll();
  }

  setLine(id, ko) {
    this.lines.set(id, ko);
    return this.draw(id);
  }

  /** 지운 조각을 메모리에서 내린다. 번역문은 남아 있어 setErasures만 다시 부르면 된다. */
  release() {
    for (const group of this.groups.values()) {
      // Safari는 캔버스를 줄여야 메모리를 바로 돌려준다.
      for (const canvas of group.querySelectorAll("canvas")) canvas.width = canvas.height = 0;
      group.remove();
    }
    for (const store of [this.erasures, this.groups, this.patches]) store.clear();
  }

  /** 화면에 보이는 폭이 달라지면 최소 글자 크기가 달라지므로 다시 놓는다. */
  resize(shownWidth) {
    if (Math.abs(shownWidth - this.shownWidth) < 1) return;
    this.shownWidth = shownWidth;
    this.drawAll();
  }

  drawAll() { return Promise.all([...this.lines.keys()].map((id) => this.draw(id))); }

  async draw(id) {
    const erasure = this.erasures.get(id), ko = this.lines.get(id);
    if (!erasure || !ko || !this.shownWidth) return;
    const { image } = this, spans = erasure.spans.map(([y, l, r]) => [y * image.height, l * image.width, r * image.width]);
    const min = (MINIMUM_SCREEN_PX[this.device] * image.width) / this.shownWidth;
    const placed = layoutText({ text: ko, spans, glyph: erasure.glyph, min, measure });
    // 번역문을 놓지 못했으면 원문도 지우지 않는다.
    const texts = placed ? this.texts(placed, ko, erasure) : [];
    if (placed && erasure.patch && !this.patches.has(id)) this.patches.set(id, patchCanvas(erasure.patch));
    const patch = placed ? await this.patches.get(id) : null;
    if (this.lines.get(id) !== ko) return; // 그사이 더 짧은 번역이 왔다.
    if (patch) {
      const [x0, y0, x1, y1] = erasure.patchBox;
      Object.assign(patch.style, { left: `${x0 * 100}%`, top: `${y0 * 100}%`, width: `${(x1 - x0) * 100}%`, height: `${(y1 - y0) * 100}%` });
    }
    const group = this.groups.get(id) ?? document.createElement("div");
    group.replaceChildren(...(patch ? [patch] : []), ...texts);
    if (!this.groups.has(id)) this.root.append(group);
    this.groups.set(id, group);
    group.placed = placed;
    if (!placed?.fits) this.onTight({ id, ko, max: placed ? placed.lines.reduce((n, line) => n + line.text.length, 0) : 4 });
  }

  texts(placed, ko, erasure) {
    const { image } = this, nodes = [];
    const add = (text, x, y, ...classes) => {
      const span = document.createElement("span");
      span.textContent = text;
      if (erasure.background < 110) classes.push("light");
      if (erasure.method !== "bubble") classes.push("halo");
      span.classList.add(...classes);
      Object.assign(span.style, { left: `${(x / image.width) * 100}%`, top: `${(y / image.height) * 100}%`, fontSize: `${(placed.size / image.width) * 100}cqw` });
      nodes.push(span);
    };
    for (const line of placed.lines) {
      if (placed.mode === "horizontal") { add(line.text, line.x, line.y); continue; }
      // 글꼴마다 세로 간격이 달라 자리를 넘길 수 있으므로 한 글자씩 놓는다. 말줄임표와 물결표는 눕힌다.
      let y = line.y;
      for (const char of line.text) {
        if (char !== " ") add(char, line.x, y, "down", ...(/[…~ー-]/.test(char) ? ["turn"] : []));
        y += advance(char) * placed.size;
      }
    }
    return nodes;
  }

  /** 대사별 배치 결과. 시험과 미리보기에서 쓴다. */
  report() { return [...this.groups].map(([id, group]) => ({ id, fits: false, ...group.placed })); }
}

// web/content/geometry.js
// 이미지의 그림 부분이 화면 어디에 있는지 구하고, 오버레이를 그 위에 맞춘다.

/** object-fit으로 생긴 여백을 뺀 그림의 위치. 요소의 콘텐츠 상자 기준(px)이다. */
function fitBox(fit, position, box, natural) {
  if (!natural.width || !natural.height || fit === "fill" || !fit) return { x: 0, y: 0, width: box.width, height: box.height };
  const contain = Math.min(box.width / natural.width, box.height / natural.height);
  const scale = { contain, cover: Math.max(box.width / natural.width, box.height / natural.height), none: 1, "scale-down": Math.min(1, contain) }[fit] ?? contain;
  const width = natural.width * scale, height = natural.height * scale;
  const [px = "50%", py = "50%"] = (position || "50% 50%").split(" ");
  const offset = (value, room) => (value.endsWith("%") ? (parseFloat(value) / 100) * room : parseFloat(value)) || 0;
  return { x: offset(px, box.width - width), y: offset(py, box.height - height), width, height };
}

/** 그림의 화면 좌표와, 요소가 잘라 보여 주는 범위. */
function pictureRect(element, natural) {
  const rect = element.getBoundingClientRect(), style = getComputedStyle(element);
  const scaleX = rect.width / (element.offsetWidth || rect.width || 1), scaleY = rect.height / (element.offsetHeight || rect.height || 1);
  const px = (name) => parseFloat(style[name]) || 0;
  const left = px("borderLeftWidth") + px("paddingLeft"), top = px("borderTopWidth") + px("paddingTop");
  const box = {
    width: rect.width / scaleX - left - px("borderRightWidth") - px("paddingRight"),
    height: rect.height / scaleY - top - px("borderBottomWidth") - px("paddingBottom"),
  };
  const background = element.tagName !== "IMG" && element.tagName !== "CANVAS";
  const size = style.backgroundSize;
  // 배경 이미지는 contain, cover, 100%만 정확히 안다. 나머지는 다루지 않는다.
  const fit = background ? { contain: "contain", cover: "cover", "100% 100%": "fill", "100%": "contain" }[size] : style.objectFit;
  if (background && !fit) return null;
  const at = fitBox(fit, background ? style.backgroundPosition : style.objectPosition, box, natural);
  const clip = { left: Math.max(0, -at.x), top: Math.max(0, -at.y), right: Math.max(0, at.x + at.width - box.width), bottom: Math.max(0, at.y + at.height - box.height) };
  return {
    x: rect.x + (left + at.x) * scaleX, y: rect.y + (top + at.y) * scaleY, width: at.width * scaleX, height: at.height * scaleY,
    clip: Object.fromEntries(Object.entries(clip).map(([side, value]) => [side, value * (side === "left" || side === "right" ? scaleX : scaleY)])),
  };
}

/** view는 그림 중 번역한 부분(0~1). 화면을 캡처해 읽은 쪽은 보이던 부분만 덮는다. */
function place(host, element, natural, view = [0, 0, 1, 1]) {
  const picture = pictureRect(element, natural);
  if (!picture || picture.width < 1) { host.style.setProperty("display", "none", "important"); return 0; }
  host.style.setProperty("display", "block", "important");
  const target = {
    x: picture.x + view[0] * picture.width, y: picture.y + view[1] * picture.height,
    width: (view[2] - view[0]) * picture.width, height: (view[3] - view[1]) * picture.height,
  };
  // 조상에 transform이 걸려 있으면 CSS 길이와 화면 길이가 다르다. 지금 배율로 되돌려 계산한다.
  const now = host.getBoundingClientRect(), scaleX = now.width / host.offsetWidth || 1, scaleY = now.height / host.offsetHeight || 1;
  const set = (name, value) => {
    const old = parseFloat(host.style.getPropertyValue(name)) || 0;
    if (Math.abs(old - value) > 0.05) host.style.setProperty(name, `${value}px`, "important");
  };
  set("width", target.width / scaleX);
  set("height", target.height / scaleY);
  set("left", (parseFloat(host.style.left) || 0) + (target.x - now.x) / scaleX);
  set("top", (parseFloat(host.style.top) || 0) + (target.y - now.y) / scaleY);
  const { clip } = picture, cut = [clip.top / scaleY, clip.right / scaleX, clip.bottom / scaleY, clip.left / scaleX];
  host.style.setProperty("clip-path", cut.some((v) => v > 0.5) ? `inset(${cut.map((v) => `${v}px`).join(" ")})` : "none", "important");
  return target.width;
}

// web/content/images.js
// 페이지에서 만화 이미지를 찾고, 이미지 내용을 받아 온다.
const MINIMUM_SIDE = 300, MINIMUM_SHOWN = 160;
const ask = (message) => browser.runtime.sendMessage(message).then((reply) => {
  if (!reply?.ok) throw new Error(reply?.error ?? "확장에서 답이 없습니다.");
  return reply.value;
});

/** {element, key, natural, url}. key가 달라지면 다른 그림이다. url이 없으면 페이지 안에서만 읽을 수 있다. */
function findImages() {
  const found = [], shown = (element) => {
    const { width, height } = element.getBoundingClientRect();
    return Math.min(width, height) >= MINIMUM_SHOWN;
  };
  const big = ({ width, height }) => Math.min(width, height) >= MINIMUM_SIDE;
  const remote = (url) => (/^https?:/.test(url) ? url : null);
  for (const element of document.images) {
    const url = element.currentSrc || element.src, natural = { width: element.naturalWidth, height: element.naturalHeight };
    if (url && element.complete && big(natural) && shown(element)) found.push({ element, key: url, natural, url: remote(url) });
  }
  for (const element of document.querySelectorAll("canvas")) {
    const natural = { width: element.width, height: element.height };
    if (big(natural) && shown(element)) found.push({ element, key: signature(element), natural, url: null });
  }
  const seen = document.querySelectorAll("div, a, section, li, figure, span");
  if (seen.length < 4000) for (const element of seen) {
    if (element.offsetWidth < MINIMUM_SHOWN || element.offsetHeight < MINIMUM_SHOWN) continue;
    const url = getComputedStyle(element).backgroundImage.match(/^url\("(.+)"\)$/)?.[1];
    const natural = url && backgroundSize(url);
    if (natural && big(natural)) found.push({ element, key: url, natural, url: remote(url) });
  }
  return found.sort((a, b) => (a.element.compareDocumentPosition(b.element) & Node.DOCUMENT_POSITION_FOLLOWING ? -1 : 1));
}

const backgrounds = new Map();
let onBackground = () => {};
const whenBackgroundLoads = (callback) => { onBackground = callback; };
function backgroundSize(url) {
  if (!backgrounds.has(url)) {
    const image = new Image();
    backgrounds.set(url, null);
    image.onload = () => { backgrounds.set(url, { width: image.naturalWidth, height: image.naturalHeight }); onBackground(); };
    image.src = url;
  }
  return backgrounds.get(url);
}

/** 캔버스는 주소가 없어, 작게 줄인 모양으로 그림이 바뀌었는지 안다. */
function signature(canvas) {
  try {
    const small = Object.assign(document.createElement("canvas"), { width: 16, height: 16 }), context = small.getContext("2d");
    context.drawImage(canvas, 0, 0, 16, 16);
    return `canvas:${canvas.width}x${canvas.height}:${context.getImageData(0, 0, 16, 16).data.join("")}`;
  } catch {
    return `canvas:${canvas.width}x${canvas.height}`;
  }
}

const encode = (blob) => new Promise((resolve, reject) => {
  const reader = new FileReader();
  reader.onload = () => resolve(reader.result.slice(reader.result.indexOf(",") + 1));
  reader.onerror = () => reject(reader.error);
  reader.readAsDataURL(blob);
});
const canvasOf = (width, height, draw) => {
  const canvas = Object.assign(document.createElement("canvas"), { width, height });
  draw(canvas.getContext("2d"));
  return new Promise((resolve, reject) => canvas.toBlob((blob) => (blob ? resolve(blob) : reject(new Error("빈 그림"))), "image/png"));
};

/**
 * 페이지 안에서 이미지를 읽는다. 차례로: 주소로 받기, 캔버스로 옮기기, 화면 캡처.
 * 돌려주는 값: { image: base64, view: 그림 중 읽은 부분 }. 캡처가 필요한데 화면에 없으면 null.
 */
async function readImage({ element, natural, key }) {
  if (/^(https?|blob|data):/.test(key)) {
    try {
      const blob = await (await fetch(key)).blob();
      if (blob.size && !/^(text|application\/json)/.test(blob.type)) return { image: await encode(blob), view: [0, 0, 1, 1] };
    } catch { /* 다음 방법으로 */ }
  }
  if (element.tagName === "IMG" || element.tagName === "CANVAS") {
    try {
      return { image: await encode(await canvasOf(natural.width, natural.height, (c) => c.drawImage(element, 0, 0))), view: [0, 0, 1, 1] };
    } catch { /* 다른 사이트의 그림은 캔버스로 읽을 수 없다. */ }
  }
  return window === window.top ? capture(element, natural) : null;
}

async function capture(element, natural) {
  const p = pictureRect(element, natural);
  if (!p) return null;
  // 손가락으로 확대한 화면은 페이지의 일부만 캡처된다.
  const v = visualViewport, screen = { left: v.offsetLeft, top: v.offsetTop, right: v.offsetLeft + v.width, bottom: v.offsetTop + v.height };
  const left = Math.max(screen.left, p.x + p.clip.left), top = Math.max(screen.top, p.y + p.clip.top);
  const right = Math.min(screen.right, p.x + p.width - p.clip.right), bottom = Math.min(screen.bottom, p.y + p.height - p.clip.bottom);
  if (right - left < MINIMUM_SHOWN || bottom - top < MINIMUM_SHOWN) return null;
  const url = await ask({ type: "capture" });
  const bitmap = await createImageBitmap(await (await fetch(url)).blob());
  const ratio = bitmap.width / v.width, width = Math.round((right - left) * ratio), height = Math.round((bottom - top) * ratio);
  const blob = await canvasOf(width, height, (c) => c.drawImage(bitmap, (screen.left - left) * ratio, (screen.top - top) * ratio));
  bitmap.close();
  return { image: await encode(blob), view: [(left - p.x) / p.width, (top - p.y) / p.height, (right - p.x) / p.width, (bottom - p.y) / p.height] };
}

// web/content/controls.js
// 번역을 끄는 단추와, 끈 페이지·이미지의 목록. 목록은 이 기기의 확장 저장소에만 둔다.
const LIMIT = 1000; // 오래된 것부터 잊는다.

const excluded = {
  pages: new Set(), images: new Set(),
  address: () => location.href.replace(/#.*$/, ""),
  async load() {
    const saved = (await browser.storage.local.get("excluded")).excluded ?? {};
    this.pages = new Set(saved.pages);
    for (const url of saved.images ?? []) this.images.add(url);
  },
  hasPage() { return this.pages.has(this.address()); },
  hasImage(key) { return this.images.has(key); },
  setPage(off) { return this.change("pages", this.address(), off); },
  setImage(key, off) { return this.change("images", key, off); },
  async change(kind, value, off) {
    const apply = (set) => { set.delete(value); if (off) set.add(value); };
    apply(this[kind]);
    // blob이나 캔버스는 다시 열면 이름이 달라지므로 이번에만 기억한다.
    if (!/^https?:/.test(value)) return;
    const saved = (await browser.storage.local.get("excluded")).excluded ?? {}, next = new Set(saved[kind]);
    apply(next);
    await browser.storage.local.set({ excluded: { ...saved, [kind]: [...next].slice(-LIMIT) } });
  },
};

const BUTTON_STYLE = `
button { all: unset; box-sizing: border-box; pointer-events: auto; cursor: pointer; visibility: visible; white-space: nowrap;
  padding: 5px 11px; border-radius: 14px; background: rgba(20,20,20,.82); color: #fff; font: 600 12px/1.4 -apple-system, sans-serif; opacity: .55; transition: opacity .15s; }
button:hover, button:focus-visible { opacity: 1; }
button:focus-visible { outline: 2px solid #6af; outline-offset: 2px; }
button.off { background: rgba(255,255,255,.92); color: #111; box-shadow: 0 0 0 1px rgba(0,0,0,.35); }
button[hidden] { display: none; }
@media (pointer: coarse) { button { padding: 9px 13px; border-radius: 20px; font-size: 13px; opacity: .45; } }
.corner { position: absolute; inset: 8px; pointer-events: none; }
.corner button { position: sticky; top: 8px; float: right; }`;

function button(root, onClick) {
  addStyle(root, BUTTON_STYLE);
  const node = document.createElement("button");
  node.type = "button";
  // 뷰어가 누름을 쪽 넘기기로 받지 않게 막는다.
  for (const name of ["click", "pointerdown", "pointerup", "mousedown", "mouseup", "touchstart", "touchend"]) {
    node.addEventListener(name, (event) => event.stopPropagation(), { passive: true });
  }
  node.addEventListener("click", (event) => { event.preventDefault(); onClick(); });
  return node;
}

function label(node, text, title, off) {
  node.textContent = text;
  node.title = title;
  node.setAttribute("aria-label", title);
  node.classList.toggle("off", off);
}

/** 이미지 오른쪽 위 단추. 이미지가 길면 스크롤해도 화면 안에 남는다. */
function imageButton(root, onClick) {
  const short = matchMedia("(pointer: coarse)").matches; // 작은 화면에서는 그림을 덜 가리게 한다.
  const corner = document.createElement("div"), node = button(root, onClick);
  corner.className = "corner";
  corner.append(node);
  root.append(corner);
  return {
    show: (on) => { node.hidden = !on; },
    update: (state) => (state === "off" ? label(node, short ? "번역" : "번역하기", "이 이미지를 번역합니다", true) : label(node, short ? "끄기" : "번역 끄기", "이 이미지는 번역하지 않습니다", false)),
  };
}

/** 페이지 오른쪽 아래 단추. 번역할 이미지가 있는 프레임에만 보인다. */
function pageButton(onClick) {
  const short = matchMedia("(pointer: coarse)").matches;
  let host = null, node = null;
  return {
    update(on, paused) {
      if (!on && !host) return;
      if (!host) {
        host = document.createElement("mangalens-control");
        host.style.cssText = ["all: initial", "position: fixed", "right: calc(16px + env(safe-area-inset-right))", "bottom: calc(16px + env(safe-area-inset-bottom))", "z-index: 2147483647", "display: block"].map((rule) => `${rule} !important`).join(";");
        const root = host.attachShadow({ mode: "open" });
        node = button(root, onClick);
        root.append(node);
      }
      if (!host.isConnected) document.documentElement.append(host);
      host.style.setProperty("display", on ? "block" : "none", "important");
      if (paused) label(node, short ? "번역 켜기" : "이 페이지 번역 켜기", "이 페이지의 만화를 번역합니다", true);
      else label(node, short ? "번역 끄기" : "이 페이지 번역 끄기", "이 페이지는 번역하지 않습니다", false);
    },
  };
}

// web/content/main.js
// 페이지의 만화를 차례로 번역한다. 화면에 보이는 쪽이 먼저이고, 그다음 몇 쪽을 미리 처리한다.
const pages = new Map(); // 요소 → 쪽
let settings = null, visible = true, paused = false, busy = false, port = null, nextJob = 1, latest = null, memory = null, timing = null, cost = null, used = null;
let fresh = false; // ‘다시 번역’을 누른 동안에는 저장해 둔 번역을 쓰지 않는다.

const SILENCE = 90_000; // 이만큼 소식이 없으면 background가 멈춘 것으로 본다.

const near = (page, margin = 0) => {
  const r = page.element.getBoundingClientRect();
  return r.width > 0 && r.bottom > -margin && r.top < innerHeight + margin && r.right > -margin && r.left < innerWidth + margin;
};

function connect() {
  if (port) return port;
  port = browser.runtime.connect({ name: "mangalens" });
  port.onMessage.addListener(receive);
  port.onDisconnect.addListener(() => {
    // background가 종료되면 끝나지 않은 쪽만 다시 시작한다.
    port = null;
    interrupted();
  });
  return port;
}

/** 진행 중이던 쪽을 다시 줄 세운다. 이미 받은 대사는 넘겨서 이어서 한다. */
function interrupted() {
  for (const page of pages.values()) {
    if (page.state !== "running") continue;
    page.restarts += 1;
    Object.assign(page, { state: page.restarts > 3 ? "failed" : "waiting", job: null });
    if (page.state === "failed") badge(page, "번역이 자꾸 중단됩니다. 확장 버튼을 눌러 다시 시작해 주세요.");
  }
  if (settings) setTimeout(pump, 500);
}

/** iPhone에서는 연결이 끊겼다는 알림 없이 background가 멈추기도 한다. */
function watch() {
  if (![...pages.values()].some((page) => page.state === "running" && Date.now() - page.heard > SILENCE)) return;
  port?.disconnect();
  port = null;
  interrupted();
}

/** 주소가 바뀌었거나 사용자가 껐을 때, 이 페이지를 번역할지 다시 정한다. */
function setPaused(value) {
  if (paused === value) return;
  paused = value;
  if (paused) for (const page of pages.values()) cancel(page);
  repositionAll();
}

function scan() {
  if (!settings) return;
  setPaused(excluded.hasPage());
  const found = findImages(), alive = new Set(found.map((f) => f.element));
  for (const [element, page] of pages) if (!alive.has(element) && !(element.isConnected && element.getBoundingClientRect().width === 0)) drop(page);
  for (const item of found) {
    const old = pages.get(item.element);
    if (old?.key === item.key) continue;
    if (old) drop(old);
    const page = { ...item, state: excluded.hasImage(item.key) ? "off" : "waiting", finished: false, job: null, lines: [], view: [0, 0, 1, 1], tight: new Map(), attempts: 0, restarts: 0, seen: null, released: false, fresh };
    pages.set(item.element, page);
    attach(page); // 번역하기 전에도 끌 수 있게 단추부터 놓는다.
  }
  // 새로 나타난 쪽이 앞에 끼어들 수 있으므로 문서 순서를 다시 맞춘다.
  const order = found.map((f) => [f.element, pages.get(f.element)]);
  for (const [element, page] of order) { pages.delete(element); pages.set(element, page); }
  pump();
}

function drop(page) {
  cancel(page);
  page.host?.remove();
  resizes.unobserve(page.element);
  pages.delete(page.element);
}

function cancel(page) {
  if (page.job) port?.postMessage({ type: "cancel", job: page.job });
  page.job = null;
  if (page.state === "running") page.state = "waiting";
}

function pump() {
  control.update(settings && pages.size > 0, paused);
  if (!settings || paused) return report();
  const list = [...pages.values()], shown = list.filter((page) => near(page));
  const last = shown.length ? list.indexOf(shown.at(-1)) : -1;
  const wanted = shown.concat(last < 0 ? [] : list.slice(last + 1, last + 1 + (busy && settings.light ? 0 : settings.ahead)));
  // 빠르게 넘겨 지나간 쪽은 멈춘다. 이미 나온 대사는 남겨 두고, 돌아오면 이어서 한다.
  for (const page of list) if (page.state === "running" && !wanted.includes(page)) cancel(page);
  tidyMemory(list, shown);
  let running = list.filter((page) => page.state === "running").length;
  for (const page of wanted) {
    if (running >= (busy ? 1 : settings.parallel)) break;
    // 기기에서 글자를 읽는 일은 한 쪽씩 한다. 동시에 하면 화면에 보이는 쪽까지 늦어진다.
    if (list.some((p) => p.state === "running" && !p.read)) break;
    // 캡처로 읽어야 하는 쪽은 화면에 보일 때만 시도한다.
    if (page.state !== "waiting" || (page.needsView && !shown.includes(page))) continue;
    running += 1;
    run(page);
  }
  for (const page of list) page.toggle?.update(page.state, paused);
  report();
}

/** 멀리 지나온 쪽의 지운 조각을 내리고, 다시 가까워지면 만든다. 번역 API는 다시 부르지 않는다. */
function tidyMemory(list, shown) {
  if (!shown.length) return;
  const first = list.indexOf(shown[0]), last = list.indexOf(shown.at(-1));
  list.forEach((page, i) => {
    const far = i < first - settings.keep || i > last + settings.keep;
    if (page.state !== "done" || page.empty) return;
    if (far && !page.released) {
      page.overlay.release();
      page.released = true;
    } else if (page.released && i >= first - 1 && i <= last + 1) {
      page.released = false;
      Object.assign(page, { state: "waiting", redraw: true });
    }
  });
}

/** 이미지 하나의 번역을 끄거나 다시 켠다. 이미 번역한 쪽은 다시 요청하지 않는다. */
function toggleImage(page) {
  const off = page.state !== "off";
  if (off) cancel(page);
  page.state = off ? "off" : page.finished ? "done" : "waiting";
  if (off) badge(page, "");
  excluded.setImage(page.key, off);
  reposition(page);
  page.toggle.update(page.state, paused);
  pump();
}

async function run(page) {
  const job = nextJob++, index = [...pages.values()].indexOf(page);
  Object.assign(page, { state: "running", job, read: false, heard: Date.now() });
  attach(page);
  if (!page.redraw) badge(page, "번역 중…");
  const before = [...pages.values()].slice(0, index).reverse().find((p) => p.lines.length);
  const message = {
    type: "translate", job, redraw: page.redraw ?? false, previous: before?.lines.slice(-5) ?? [], seen: page.seen, fresh: page.fresh ?? false,
    known: [...page.numbers.values()].map(({ n, text, ko }) => ({ n, ja: text, ko })),
  };
  if (page.url && !page.local) return connect().postMessage({ ...message, url: page.url });
  let read = null;
  try { read = await readImage(page); } catch { /* 아래에서 알린다. */ }
  if (page.job !== job) return;
  if (!read) {
    page.needsView = true;
    page.attempts += 1;
    Object.assign(page, { job: null, state: page.attempts < 3 && !near(page) ? "waiting" : "failed" });
    badge(page, page.state === "failed" ? "이 사이트의 이미지를 읽을 수 없습니다." : "");
    return pump();
  }
  page.view = read.view;
  reposition(page);
  connect().postMessage({ ...message, image: read.image });
}

function receive(message) {
  const page = [...pages.values()].find((p) => p.job === message.job || (message.type === "shorter" && p.lastJob === message.job));
  if (!page) return;
  page.heard = Date.now();
  const handlers = {
    needImage() { page.local = true; page.state = "waiting"; page.job = null; run(page); },
    read() {
      page.read = true;
      busy = message.busy;
      if (message.memory) memory = message.memory;
      pump();
    },
    vision() { page.seen = message.results; },
    redrawn() {
      Object.assign(page, { state: "done", job: null, redraw: false });
      pump();
    },
    erased() { page.overlay.setErasures(message); },
    line() {
      page.numbers.set(message.id, { n: message.n, text: message.text, ko: message.ko });
      if (message.fixed) page.tight.set(message.id, null); // 전에 이미 줄여 본 대사
      // 부호뿐인 대사는 원본을 그대로 둔다.
      if (/[\p{L}\p{N}]/u.test(message.ko)) page.overlay.setLine(message.id, message.ko);
    },
    shorter() {
      const id = [...page.numbers].find(([, line]) => line.n === message.n)?.[0];
      if (!id) return;
      page.numbers.get(id).ko = message.ko;
      page.overlay.setLine(id, message.ko);
    },
    notice() { latest = { action: message.action, message: message.message }; },
    finished() {
      Object.assign(page, { state: message.state === "stopped" ? "failed" : "done", lines: message.lines, ms: message.ms, finished: message.state !== "stopped", empty: message.state === "empty", lastJob: page.job, job: null });
      timing = message.ms;
      cost = message.cost ?? null;
      if (message.used?.length || message.problem) used = message.used; // 저장해 둔 번역을 보여 줄 때는 그대로 둔다.
      badge(page, message.state === "stopped" ? latest?.message : message.failed ? `번역하지 못한 대사 ${message.failed}개${message.problem ? `. ${message.problem}` : ""}` : "");
      const long = [...page.tight.values()].filter(Boolean);
      if (long.length) port?.postMessage({ type: "shorten", job: page.lastJob, items: long });
      // 키나 크레딧 문제는 다음 쪽도 똑같이 실패하므로 멈춘다.
      if (message.state === "stopped" && ["key", "credit", "limit"].includes(latest?.action)) settings = null;
      pump();
    },
    failed() {
      Object.assign(page, { state: "failed", job: null, redraw: false });
      latest = { action: message.action, message: message.message };
      badge(page, message.message);
      if (["key", "credit"].includes(message.action)) settings = null;
      pump();
      report();
    },
  };
  handlers[message.type]?.();
}

function attach(page) {
  if (page.host?.isConnected) return reposition(page);
  const host = page.host ?? document.createElement("mangalens-overlay");
  if (!page.host) {
    host.style.cssText = ["all: initial", "position: absolute", "left: 0px", "top: 0px", "width: 1px", "height: 1px", "display: block",
      "container-type: inline-size", "pointer-events: none", `z-index: ${(parseInt(getComputedStyle(page.element).zIndex, 10) || 0) + 1}`].map((rule) => `${rule} !important`).join(";");
    page.host = host;
    page.numbers = new Map();
    page.overlay = new Overlay(host, {
      device: settings?.phone ? "phone" : "mac",
      onTight: ({ id, ko, max }) => {
        const line = page.numbers.get(id);
        if (!line || page.tight.has(id)) return;
        page.tight.set(id, { ...line, ko, max });
        if (page.state === "done") port?.postMessage({ type: "shorten", job: page.lastJob, items: [page.tight.get(id)] });
      },
    });
    const note = document.createElement("div");
    note.style.cssText = "position:absolute;top:8px;left:8px;max-width:calc(100% - 32px);padding:4px 10px;border-radius:12px;background:rgba(20,20,20,.8);color:#fff;font:12px/1.5 -apple-system,sans-serif;white-space:normal";
    note.hidden = true;
    page.note = note;
    page.overlay.root.append(note);
    page.toggle = imageButton(page.overlay.root, () => toggleImage(page));
    page.toggle.update(page.state, paused);
    resizes.observe(page.element);
  }
  // 같은 부모 안에 두어야 스크롤과 확대를 함께 따라간다.
  const anchor = page.element.tagName === "IMG" || page.element.tagName === "CANVAS" ? page.element.closest("picture") ?? page.element : null;
  if (anchor) anchor.after(host); else page.element.append(host);
  reposition(page);
}

function badge(page, text) {
  page.note.textContent = text || "";
  page.note.style.display = text ? "block" : "none";
}

function reposition(page) {
  if (!page.host?.isConnected) return;
  const width = place(page.host, page.element, page.natural, page.view);
  page.host.style.setProperty("visibility", visible && !paused && page.state !== "off" ? "visible" : "hidden", "important");
  page.toggle.show(!paused && !page.empty);
  if (width) page.overlay.resize(width);
}

const repositionAll = () => { for (const page of pages.values()) if (page.host && near(page, 2000)) reposition(page); };
const control = pageButton(async () => {
  await excluded.setPage(!paused);
  setPaused(!paused);
  scan();
});
let queued = false, scanTimer = 0;
const soon = () => {
  if (queued) return;
  queued = true;
  requestAnimationFrame(() => { queued = false; repositionAll(); pump(); });
};
const rescan = () => { clearTimeout(scanTimer); scanTimer = setTimeout(scan, 200); };

const resizes = new ResizeObserver(soon);
const ours = (node) => node.nodeName === "MANGALENS-OVERLAY" || node.nodeName === "MANGALENS-CONTROL";
new MutationObserver((records) => {
  const relevant = records.some((r) => !ours(r.target) && (r.type === "attributes" || [...r.addedNodes, ...r.removedNodes].some((node) => !ours(node))));
  if (relevant) { soon(); rescan(); }
  // 페이지가 다시 그리면서 오버레이만 지운 경우
  for (const page of pages.values()) if (page.host && !page.host.isConnected && page.element.isConnected) attach(page);
}).observe(document.documentElement, { childList: true, subtree: true, attributes: true, attributeFilter: ["src", "srcset", "style", "class"] });
addEventListener("scroll", soon, { capture: true, passive: true });
addEventListener("resize", soon);
addEventListener("load", (event) => { if (event.target?.tagName === "IMG") rescan(); }, true);
addEventListener("transitionend", soon, true);
whenBackgroundLoads(rescan);
// 이벤트 없이 바뀌는 캔버스와 위치를 가끔 확인한다.
setInterval(() => {
  if (document.hidden || !settings) return;
  watch();
  repositionAll();
  if (document.querySelector("canvas")) scan();
}, 1000);

/** 팝업이 열려 있으면 진행 상황을 알린다. 팝업은 프레임별 상황을 더해서 보여 준다. */
function report() {
  const list = [...pages.values()], count = (state) => list.filter((page) => page.state === state).length;
  browser.runtime.sendMessage({
    type: "progress", visible, paused, off: count("off"), total: list.length, done: count("done"), running: count("running"), failed: count("failed"), notice: latest, memory, timing, cost, used,
  }).catch(() => {});
}

async function start(message) {
  await excluded.load();
  // 팝업에서 직접 누르면, 꺼 두었던 페이지도 다시 켠다.
  if (message.resume) await excluded.setPage(false);
  // again: 설정을 바꾼 뒤 처음부터 다시 번역한다.
  if (message.again) for (const page of [...pages.values()]) drop(page);
  fresh = message.again;
  settings = message.settings;
  visible = true;
  latest = null;
  for (const page of pages.values()) if (page.state === "failed") Object.assign(page, { state: "waiting", attempts: 0 });
  repositionAll();
  scan();
  fresh = false;
}

browser.runtime.onMessage.addListener((message) => {
  if (message?.type === "start") start(message);
  if (message?.type === "show") {
    visible = message.visible;
    repositionAll();
  }
  if (["show", "status"].includes(message?.type)) report();
  return false;
});

})();
