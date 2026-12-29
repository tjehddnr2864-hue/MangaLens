// 이미지의 그림 부분이 화면 어디에 있는지 구하고, 오버레이를 그 위에 맞춘다.

/** object-fit으로 생긴 여백을 뺀 그림의 위치. 요소의 콘텐츠 상자 기준(px)이다. */
export function fitBox(fit, position, box, natural) {
  if (!natural.width || !natural.height || fit === "fill" || !fit) return { x: 0, y: 0, width: box.width, height: box.height };
  const contain = Math.min(box.width / natural.width, box.height / natural.height);
  const scale = { contain, cover: Math.max(box.width / natural.width, box.height / natural.height), none: 1, "scale-down": Math.min(1, contain) }[fit] ?? contain;
  const width = natural.width * scale, height = natural.height * scale;
  const [px = "50%", py = "50%"] = (position || "50% 50%").split(" ");
  const offset = (value, room) => (value.endsWith("%") ? (parseFloat(value) / 100) * room : parseFloat(value)) || 0;
  return { x: offset(px, box.width - width), y: offset(py, box.height - height), width, height };
}

/** 그림의 화면 좌표와, 요소가 잘라 보여 주는 범위. */
export function pictureRect(element, natural) {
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
export function place(host, element, natural, view = [0, 0, 1, 1]) {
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
