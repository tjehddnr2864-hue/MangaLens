// 페이지에서 만화 이미지를 찾고, 이미지 내용을 받아 온다.
const MINIMUM_SIDE = 300, MINIMUM_SHOWN = 160;
const ask = (message) => browser.runtime.sendMessage(message).then((reply) => {
  if (!reply?.ok) throw new Error(reply?.error ?? "확장에서 답이 없습니다.");
  return reply.value;
});

/** {element, key, natural, url}. key가 달라지면 다른 그림이다. url이 없으면 페이지 안에서만 읽을 수 있다. */
export function findImages() {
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
export const whenBackgroundLoads = (callback) => { onBackground = callback; };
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
export async function readImage({ element, natural, key }) {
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
