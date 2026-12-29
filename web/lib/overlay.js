// 원본 이미지 위에 지운 조각과 번역문을 얹는다. 위치와 크기를 모두 비율로 두어 확대하거나 줄여도 어긋나지 않는다.
import { advance, layoutText } from "./layout.js";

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
export function measure(text) {
  if (!widths.has(text)) {
    context ??= document.createElement("canvas").getContext("2d");
    context.font = `${WEIGHT} 100px ${FONT}`;
    widths.set(text, context.measureText(text).width / 100);
  }
  return widths.get(text);
}

/** 사이트의 보안 정책(CSP)에 막히지 않는 방법으로 스타일을 넣는다. */
export function addStyle(root, css) {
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
export class Overlay {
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
