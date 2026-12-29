// 업체가 안내하는 요청 코드(cURL, Python, JavaScript)를 읽어 연결 정보로 바꾼다. 코드는 실행하지 않고 글자로만 읽는다.

const SHAPES = [ // 주소 끝부분 → 요청 형식
  { route: "openai", end: /\/chat\/completions\/?$/ },
  { route: "claude", end: /\/messages\/?$/ },
  { route: "gemini", end: /\/models\/[^/]+:(stream)?generateContent$/i },
  { route: "openai", end: /\/(responses|completions|embeddings|models)\/?$/, swap: "/chat/completions" },
];
const AUTH = /^(authorization|x-api-key|api-key|apikey|x-goog-api-key|x-api-token|x-auth-token)$/i;
const SKIP = /^(content-type|content-length|accept.*|user-agent|referer|http-referer|origin|host|cookie|connection|x-title|anthropic-version|anthropic-dangerous.*)$|key|token|secret|auth/i;
const BLANK = "\u0001"; // 코드에서 변수가 있던 자리
const placeholder = (text) => text.includes(BLANK) || /your|xxx|\.\.\.|…|[<>$*{}]|api[_-]?key|replace|example|여기|입력/i.test(text);

export class CodeError extends Error {}

/** 저장된 연결 정보를 다시 확인한다. 쓸 수 없으면 null. */
export function cleanCustom(spec) {
  try {
    const url = new URL(spec.url), local = ["localhost", "127.0.0.1"].includes(url.hostname);
    if (!(url.protocol === "https:" || (url.protocol === "http:" && local)) || url.username || url.password) return null;
    if (!["openai", "claude", "gemini"].includes(spec.route) || !/^custom-[a-z0-9]{1,16}$/.test(spec.id) || !AUTH.test(spec.auth.name)) return null;
    const extra = Object.entries(spec.extra ?? {}).filter(([name, value]) => /^[A-Za-z][\w-]*$/.test(name) && !SKIP.test(name) && /^[\x20-\x7e]{1,200}$/.test(value)).slice(0, 8);
    return {
      id: spec.id, name: String(spec.name).slice(0, 60), route: spec.route, url: url.href, model: String(spec.model),
      auth: { name: spec.auth.name, prefix: /^([A-Za-z-]+ )?$/.test(spec.auth.prefix) ? spec.auth.prefix : "" }, extra: Object.fromEntries(extra),
    };
  } catch { return null; }
}

/** 같은 주소는 항상 같은 이름을 받는다. 코드를 다시 붙여 넣으면 기존 연결을 고친다. */
function idOf(url) {
  let hash = 0xcbf29ce484222325n;
  for (const c of new TextEncoder().encode(url)) hash = BigInt.asUintN(64, (hash ^ BigInt(c)) * 0x100000001b3n);
  return `custom-${hash.toString(36)}`;
}

/** 요청 코드 → { spec, key }. key는 코드에 진짜 키가 적혀 있을 때만 있다. 읽을 수 없으면 CodeError를 던진다. */
export function parseCode(source) {
  if (!source.trim()) throw new CodeError("업체에서 받은 요청 코드를 붙여 넣어 주세요.");
  if (source.length > 30_000) throw new CodeError("코드가 너무 깁니다. 요청을 보내는 예제 하나만 붙여 넣어 주세요.");
  let code = source.replace(/[“”]/g, '"').replace(/[‘’]/g, "'").replace(/[\\^`]\r?\n/g, " ").replace(/\\"/g, '"');

  // 주소를 담은 변수(BASE_URL 등)를 쓰인 자리에 채운다.
  for (const [, name, url] of [...code.matchAll(/([A-Za-z_]\w*)["']?\s*[:=]\s*["'`]?(https?:\/\/[^"'`\s,;)]+)/g)]) {
    const base = url.replace(/\/+$/, "");
    code = code.replaceAll(`\${${name}}`, base).replaceAll(`{${name}}`, base).replace(new RegExp(`\\$${name}\\b`, "g"), () => base)
      .replace(new RegExp(`\\b${name}\\s*\\+\\s*["'\`]`, "g"), () => `"${base}`);
  }
  code = code.replace(/\$\{[^}\n]*\}/g, BLANK).replace(/\{[A-Za-z_][\w.]*(\[["']?\w+["']?\])?\}/g, BLANK);

  const { route, url, inUrl } = findEndpoint(code);
  const headers = findHeaders(code);
  const said = headers.find(([name]) => AUTH.test(name) && !(route === "claude" && /^authorization$/i.test(name) && headers.some(([n]) => /^x-api-key$/i.test(n))));
  const standard = { openai: ["Authorization", "Bearer "], claude: ["x-api-key", ""], gemini: ["x-goog-api-key", ""] }[route];
  const prefix = said && (/^(Bearer|Token|Key|Api-Key)\s/i.exec(said[1])?.[1] ?? "");
  const auth = said ? { name: said[0], prefix: prefix ? `${prefix} ` : "" } : { name: standard[0], prefix: standard[1] };

  const literal = [said?.[1].slice(auth.prefix.length), /(?:api[_-]?key|token)\w*["']?\s*[:=]\s*["'`]([^"'`\s]{16,})["'`]/i.exec(code)?.[1]]
    .map((value) => value?.trim()).find((value) => value && /^[\x21-\x7e]{16,}$/.test(value) && !placeholder(value));
  const model = inUrl ?? /\bmodel["']?\s*[:=]\s*["'`]([^"'`\s]+)["'`]/.exec(code)?.[1] ?? "";
  const extra = Object.fromEntries(headers.filter(([name, value]) => !AUTH.test(name) && !SKIP.test(name) && !placeholder(value)));
  const spec = cleanCustom({ id: idOf(url.href), name: url.hostname.replace(/^(api|www)\./, ""), route, url: url.href, auth, extra, model: placeholder(model) ? "" : model });
  if (!spec) throw new CodeError("이 주소로는 연결할 수 없습니다. https로 시작하는 주소가 필요합니다.");
  return { spec, key: literal ?? null };
}

function findEndpoint(code) {
  const urls = [...code.matchAll(/https?:\/\/[^\s"'`<>\\,;)]+/g)].map(([text]) => text).filter((text) => !text.includes(BLANK) || /:(stream)?generateContent/i.test(text));
  const make = (text) => {
    let url;
    try { url = new URL(text.replaceAll(BLANK, "MODEL")); } catch { throw new CodeError("코드에 있는 주소를 읽을 수 없습니다."); }
    if (!url.hostname.includes(".") && url.hostname !== "localhost") throw new CodeError("주소가 예시로 적혀 있습니다. 실제 주소가 들어간 코드를 붙여 넣어 주세요.");
    if (/(^|\.)example\.(com|org)$|^your[-_.]/i.test(url.hostname)) throw new CodeError("주소가 예시로 적혀 있습니다. 실제 주소가 들어간 코드를 붙여 넣어 주세요.");
    url.hash = "";
    // 주소에 붙은 키는 남기지 않고 헤더로 보낸다.
    for (const name of [...url.searchParams.keys()]) if (/key|token|^alt$/i.test(name)) url.searchParams.delete(name);
    return url;
  };
  for (const { route, end, swap } of SHAPES) {
    for (const text of urls) {
      const url = make(text);
      if (!end.test(url.pathname)) continue;
      let inUrl = null;
      if (route === "gemini") {
        inUrl = decodeURIComponent(/\/models\/([^/]+):/.exec(url.pathname)[1]);
        if (inUrl === "MODEL") inUrl = null;
        url.pathname = url.pathname.replace(/\/models\/[^/]+$/, "/models");
      } else if (swap) url.pathname = url.pathname.replace(end, swap);
      return { route, url, inUrl };
    }
  }
  // SDK 코드에는 앞부분 주소만 있다. 주소가 없으면 그 회사의 기본 주소다.
  const claude = /\bAnthropic\s*\(|from\s+anthropic|@anthropic-ai/.test(code);
  const base = /(?:base_?url|api_?base|endpoint)\w*["']?\s*[:=]\s*["'`]?(https?:\/\/[^\s"'`<>\\,;)]+)/i.exec(code)?.[1]
    ?? (claude ? "https://api.anthropic.com" : /\bOpenAI\s*\(/.test(code) ? "https://api.openai.com/v1" : null);
  if (!base || base.includes(BLANK)) throw new CodeError("코드에서 API 주소를 찾지 못했습니다. ‘대화(Chat Completions)’ 요청 예제를 붙여 넣어 주세요.");
  const url = make(base), path = url.pathname.replace(/\/+$/, "");
  url.pathname = claude ? `${path.replace(/\/v1$/, "")}/v1/messages` : `${path}/chat/completions`;
  return { route: claude ? "claude" : "openai", url, inUrl: null };
}

/** 코드에 적힌 헤더 [[이름, 값]]. 값이 변수면 빈자리 표시가 들어간다. */
function findHeaders(code) {
  const found = [...code.matchAll(/(?:-H|--header)\s*(["'])([A-Za-z][\w-]*)\s*:\s*(.*?)\1/g)].map(([, , name, value]) => [name, value]);
  for (const [, inside] of code.matchAll(/headers["']?\s*[:=]\s*(?:new\s+Headers\s*\(\s*)?\{([^{}]*)\}/gi)) {
    for (const [, name, , text] of inside.matchAll(/["']?([A-Za-z][\w-]*)["']?\s*:\s*(?:f)?(["'`])(.*?)\2/g)) found.push([name, text]);
    for (const [, name] of inside.matchAll(/["']?([A-Za-z][\w-]*)["']?\s*:\s*(?=[A-Za-z_])(?!f["'])/g)) if (!found.some(([n]) => n === name)) found.push([name, BLANK]);
  }
  return found;
}

/** 이 연결을 PROVIDERS와 같은 모양으로 만든다. */
export function toProvider({ name, route, url, auth, extra, model }) {
  const at = new URL(url), path = (from, to) => { const next = new URL(at); next.pathname = next.pathname.replace(from, to); return next; };
  const models = { openai: () => path(/\/chat\/completions(\/?)$/, "/models$1"), claude: () => path(/\/messages\/?$/, "/models"), gemini: () => new URL(at) }[route]();
  if (route === "claude") models.searchParams.set("limit", "1000");
  if (route === "gemini") models.searchParams.set("pageSize", "1000");
  return {
    name, unit: "usd", custom: true, routes: [route], base: at.origin, model, models: models.href,
    url: (_route, id, stream) => {
      if (route !== "gemini") return at.href;
      const next = path(/\/?$/, `/${id}:${stream ? "streamGenerateContent" : "generateContent"}`);
      if (stream) next.searchParams.set("alt", "sse");
      return next.href;
    },
    headers: (key) => ({
      ...extra, [auth.name]: auth.prefix + key,
      ...(route === "claude" ? { "anthropic-version": "2023-06-01" } : {}),
      ...(at.hostname === "api.anthropic.com" ? { "anthropic-dangerous-direct-browser-access": "true" } : {}),
    }),
  };
}
