// content script는 모듈을 쓸 수 없으므로 필요한 파일을 한 파일로 합친다. 실행: node scripts/build_content.mjs
import { readFile, writeFile } from "node:fs/promises";
import path from "node:path";

const root = path.resolve(import.meta.dirname, "..");
export async function bundle() {
  const parts = await Promise.all(["web/lib/layout.js", "web/lib/overlay.js", "web/content/geometry.js", "web/content/images.js", "web/content/controls.js", "web/content/main.js"].map(async (file) =>
    `// ${file}\n` + (await readFile(path.join(root, file), "utf8")).replace(/^import .*\n/gm, "").replace(/^export /gm, "")));
  return `// 자동으로 만든 파일. 고치지 말고 scripts/build_content.mjs를 실행한다.\n(() => {\nif (globalThis.mangalens) return;\nglobalThis.mangalens = true;\n${parts.join("\n")}\n})();\n`;
}
if (process.argv[1] === import.meta.filename) await writeFile(path.join(root, "web/content.js"), await bundle());
