// 번역문을 말풍선 모양에 맞춰 놓는다. 화면 없이도 시험할 수 있도록 글자 폭 재기는 measure로 받는다.
// 좌표는 모두 이미지 px이다.

export const LINE_HEIGHT = 1.22;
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
export const advance = (char) => (char === " " ? 0.4 : 1);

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
export function layoutText({ text, spans, glyph, min: comfortable, measure }) {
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
