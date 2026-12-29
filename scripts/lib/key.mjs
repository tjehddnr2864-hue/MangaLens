// API 키를 화면에 보이지 않게 입력받는다. 파일에 저장하지 않는다.
const QUESTION = "Baze API 키 (입력해도 보이지 않습니다): ";

/** 키로 쓸 수 없는 까닭. 입력한 내용은 화면에 보이지 않는다. */
function problem(key) {
  if (!key) return "입력된 내용이 없습니다.";
  if (/[^\x21-\x7e]/.test(key)) return "키에 한글이나 빈칸이 섞여 있습니다. 다른 글이 복사된 것 같습니다.";
  return key.length < 16 ? "키가 너무 짧습니다." : null;
}

export function askKey() {
  if (process.env.BAZE_API_KEY) return Promise.resolve(process.env.BAZE_API_KEY);
  if (!process.stdin.isTTY) throw new Error("터미널에서 직접 실행해 주세요.");
  // 숨김 모드를 먼저 켜야 안내가 보이자마자 붙여 넣은 키도 화면에 남지 않는다.
  process.stdin.setRawMode(true).resume().setEncoding("utf8");
  process.stdout.write(QUESTION);
  return new Promise((resolve) => {
    let key = "";
    const onData = (chunk) => {
      for (const c of chunk) {
        if (c === "\u0003") { process.stdin.setRawMode(false); process.stdout.write("\n"); process.exit(130); }
        if (c === "\r" || c === "\n") {
          const entered = key.replace(/\u001b\[20[01]~/g, "").trim(), wrong = problem(entered);
          key = "";
          process.stdout.write("\n");
          if (wrong) { process.stdout.write(`${wrong} Baze에서 키를 다시 복사해 붙여 넣어 주세요.\n${QUESTION}`); return; }
          process.stdin.off("data", onData);
          process.stdin.setRawMode(false).pause();
          return resolve(entered);
        }
        key = c === "\u007f" ? key.slice(0, -1) : key + c;
      }
    };
    process.stdin.on("data", onData);
  });
}
