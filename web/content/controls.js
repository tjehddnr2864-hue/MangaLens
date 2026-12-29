// 번역을 끄는 단추와, 끈 페이지·이미지의 목록. 목록은 이 기기의 확장 저장소에만 둔다.
const LIMIT = 1000; // 오래된 것부터 잊는다.

export const excluded = {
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
export function imageButton(root, onClick) {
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
export function pageButton(onClick) {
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
