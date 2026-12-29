/**
 * 글에서 완성된 JSON 객체를 차례로 꺼낸다. 코드 블록 표시, 배열 괄호, 설명문은 건너뛴다.
 * rest는 아직 끝나지 않은 뒷부분이다. 실시간으로 받을 때 다음 글을 이어 붙여 다시 부른다.
 */
export function jsonObjects(text) {
  const items = [];
  let end = 0;
  for (const match of text.matchAll(/\{(?:[^{}"]|"(?:[^"\\]|\\.)*")*\}/g)) {
    end = match.index + match[0].length;
    try { items.push(JSON.parse(match[0])); } catch { /* 깨진 줄은 빠진 답으로 처리된다. */ }
  }
  return { items, rest: text.slice(end) };
}
