// 작품별 용어집. { works: [{id, name, text}], places: { 주소 앞부분: 작품 id } }로 저장한다.
const NAMES = 100, NOTES = 1000;

/** "田中 = 다나카"는 이름으로, 나머지 줄은 말투 메모로 읽는다. */
export function parseGlossary(text = "") {
  const names = [], notes = [];
  for (const line of text.split("\n").map((l) => l.trim()).filter(Boolean)) {
    const [, ja, ko] = /^([^=＝→]+?)\s*[=＝→]\s*(.+)$/.exec(line) ?? [];
    if (ja) names.push({ ja, ko }); else notes.push(line);
  }
  return { names: names.slice(0, NAMES), notes: notes.join("\n").slice(0, NOTES) };
}

/** 같은 작품으로 볼 주소 앞부분. /title/chapter-1/ 이면 /title/ 까지다. */
export function placeOf(url) {
  const { origin, pathname } = new URL(url);
  return origin + pathname.replace(/\/+$/, "").replace(/[^/]*$/, "") ;
}

/** 이 주소에 쓸 작품. 가장 길게 맞는 앞부분을 고른다. */
export function workFor(url, { works = [], places = {} } = {}) {
  if (!url) return null;
  const place = Object.keys(places).filter((p) => url.startsWith(p)).sort((a, b) => b.length - a.length)[0];
  return works.find((work) => work.id === places[place]) ?? null;
}
