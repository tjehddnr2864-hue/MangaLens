// 모델 경로별 요청 만들기, 답 꺼내기, 오류별 재시도.
import { LEVELS, PROVIDERS, providerOf, readCatalog, reasoning } from "./models.js";

/** 이미지 한 장과 지시문을 모델 경로에 맞는 요청으로 바꾼다. */
export function buildRequest({ provider, key, model, level, prompt, image, maxTokens = 4000, mediaResolution = model.media ?? "high" }) {
  const target = PROVIDERS[provider];
  if (!target.routes.includes(model.route)) throw new Error(`${target.name}에서는 ${model.id}를 쓸 수 없습니다.`);
  const efforts = model.levels[LEVELS.indexOf(level)];
  if (efforts === undefined) throw new Error(`모르는 추론 단계입니다: ${level}`);

  const bodies = [efforts].flat().map((effort) => ({
    gemini: () => ({
      contents: [{ role: "user", parts: [{ inlineData: { mimeType: image.mime, data: image.base64 } }, { text: prompt }] }],
      generationConfig: {
        maxOutputTokens: maxTokens,
        mediaResolution: `MEDIA_RESOLUTION_${mediaResolution.toUpperCase()}`,
        ...reasoning(model, effort),
      },
    }),
    openai: () => ({
      model: model.id,
      max_tokens: maxTokens,
      ...reasoning(model, effort),
      messages: [{ role: "user", content: [
        { type: "image_url", image_url: { url: `data:${image.mime};base64,${image.base64}` } },
        { type: "text", text: prompt },
      ] }],
    }),
    claude: () => ({
      model: model.id,
      max_tokens: maxTokens,
      // Haiku 5.5는 기본으로 추론하므로 끄는 값을 반드시 보낸다.
      ...reasoning(model, effort),
      messages: [{ role: "user", content: [
        { type: "image", source: { type: "base64", media_type: image.mime, data: image.base64 } },
        { type: "text", text: prompt },
      ] }],
    }),
  })[model.route]());

  return { url: target.url(model.route, model.id), headers: requestHeaders(target, key, model), body: bodies[0], bodies, ...(target.custom ? { redirect: "error" } : {}) };
}

/** 글만 보내고 답을 실시간으로 받는 요청. 추론은 항상 끄거나 가장 낮춘다. bodies는 모델이 추론 값을 거절할 때 차례로 보낼 요청이다. */
export function buildTextRequest({ key, model, system, prompt, maxTokens = 4000 }) {
  const target = PROVIDERS[providerOf(model)], user = { role: "user", content: prompt };
  let bodies = [model.levels[0]].flat().map((effort) => {
    const off = reasoning(model, effort);
    if (model.route === "gemini") {
      return { systemInstruction: { parts: [{ text: system }] }, contents: [{ role: "user", parts: [{ text: prompt }] }], generationConfig: { maxOutputTokens: maxTokens, ...off } };
    }
    if (model.route === "claude") return { model: model.id, max_tokens: maxTokens, stream: true, ...off, system, messages: [user] };
    return { model: model.id, max_tokens: maxTokens, stream: true, stream_options: { include_usage: true }, ...off, messages: [{ role: "system", content: system }, user] };
  });
  if (target.custom && model.route === "openai") {
    // 업체마다 받는 값이 조금씩 다르다. 길이 제한의 새 이름과, 꼭 필요한 값만 남긴 요청까지 차례로 보내 본다.
    bodies = [...bodies, { model: model.id, max_tokens: maxTokens, stream: true, messages: bodies[0].messages },
      ...bodies.map(({ max_tokens, ...rest }) => ({ ...rest, max_completion_tokens: max_tokens }))];
  }
  // 다른 주소로 넘겨질 때 키가 따라가지 않게 한다.
  return { url: target.url(model.route, model.id, true), headers: requestHeaders(target, key, model), body: bodies[0], bodies, ...(target.custom ? { redirect: "error" } : {}) };
}

function requestHeaders(target, key, model) {
  return {
    "Content-Type": "application/json",
    ...target.headers(key),
    ...(model.route === "claude" ? { "anthropic-version": "2023-06-01" } : {}),
  };
}

/** 서비스에서 지금 쓸 수 있는 모델 목록. */
export async function listModels(provider, key, options = {}) {
  const target = PROVIDERS[provider];
  return readCatalog(provider, await send({ url: target.models, headers: key ? target.headers(key) : {}, ...(target.custom ? { redirect: "error" } : {}) }, { timeout: 20_000, ...options }));
}

/** 응답에서 글과 사용량을 꺼낸다. output에는 추론 토큰이 포함된다. */
export function readResponse(route, data) {
  if (route === "gemini") {
    const candidate = data.candidates?.[0];
    const usage = data.usageMetadata ?? {};
    const reasoning = usage.thoughtsTokenCount ?? 0;
    return {
      text: (candidate?.content?.parts ?? []).filter((p) => !p.thought).map((p) => p.text ?? "").join(""),
      stop: candidate?.finishReason ?? data.promptFeedback?.blockReason ?? null,
      model: data.modelVersion ?? null,
      usage: { input: usage.promptTokenCount ?? 0, output: (usage.candidatesTokenCount ?? 0) + reasoning, reasoning, ...charged(data) },
    };
  }
  if (route === "claude") {
    return {
      text: (data.content ?? []).filter((b) => b.type === "text").map((b) => b.text).join(""),
      stop: data.stop_reason ?? null,
      model: data.model ?? null,
      usage: { input: data.usage?.input_tokens ?? 0, output: data.usage?.output_tokens ?? 0, reasoning: null, ...charged(data) },
    };
  }
  const choice = data.choices?.[0];
  return {
    text: choice?.message?.content ?? "",
    stop: choice?.finish_reason ?? null,
    model: data.model ?? null,
    usage: {
      input: data.usage?.prompt_tokens ?? 0,
      output: data.usage?.completion_tokens ?? 0,
      reasoning: data.usage?.completion_tokens_details?.reasoning_tokens ?? null,
      ...charged(data),
    },
  };
}

/** 서비스가 답에 적어 준 실제 비용. Baze는 차감 크레딧(계정에 따라 없다), OpenRouter는 달러다. */
function charged(data) {
  const cost = data.billing?.deducted_credit ?? data.usage?.cost;
  return Number.isFinite(cost) ? { cost } : {};
}

/**
 * 실시간 응답(SSE)을 읽으며 글이 올 때마다 onText를 부른다.
 * 도중에 끊기면 오류를 던지지 않고 stop을 "interrupted"로 돌려준다. 이미 받은 대사를 버리지 않기 위해서다.
 */
export async function readStream(route, response, onText, signal) {
  const result = { stop: null, model: null, usage: { input: 0, output: 0, reasoning: null } };
  let finished = false, spoke = false;
  const handle = (data) => {
    if (data === "[DONE]") { finished = true; return; }
    let event;
    try { event = JSON.parse(data); } catch { return; }
    if (event.error || event.type === "error") {
      // 답을 시작한 뒤의 오류는 받은 데까지 쓰고, 하나도 받지 못했으면 까닭을 알리고 다시 시도하게 한다.
      const status = Number(event.error?.status ?? event.error?.code) || 500, said = String(event.error?.message ?? event.error ?? "").slice(0, 200);
      const failure = new ApiError(`서버가 답을 중단했습니다.${said ? ` (${said})` : ""}`, { status, code: event.error?.code ?? null, action: { 401: "key", 402: "credit", 429: "wait" }[status] ?? "model" });
      if (!spoke) throw failure;
      throw new Error("stream error");
    }
    if (route === "gemini") {
      const answer = readResponse(route, event);
      result.model = answer.model ?? result.model;
      result.stop = answer.stop ?? result.stop;
      if (event.usageMetadata) result.usage = answer.usage;
      if (answer.text) onText(answer.text);
      return;
    }
    if (route === "claude") {
      if (event.type === "message_start") {
        result.model = event.message?.model ?? null;
        result.usage.input = event.message?.usage?.input_tokens ?? 0;
      }
      if (event.type === "message_delta") {
        result.stop = event.delta?.stop_reason ?? result.stop;
        result.usage.output = event.usage?.output_tokens ?? result.usage.output;
        Object.assign(result.usage, charged(event));
      }
      if (event.type === "content_block_start" && /thinking/.test(event.content_block?.type)) result.usage.reasoning = "사고 블록 있음";
      if (event.delta?.type === "text_delta") onText(event.delta.text);
      return;
    }
    const choice = event.choices?.[0];
    result.model = event.model ?? result.model;
    result.stop = choice?.finish_reason ?? result.stop;
    if (event.usage) {
      result.usage = {
        input: event.usage.prompt_tokens ?? 0,
        output: event.usage.completion_tokens ?? 0,
        reasoning: event.usage.completion_tokens_details?.reasoning_tokens ?? null,
        ...charged(event),
      };
    }
    if (choice?.delta?.content) onText(choice.delta.content);
  };

  const say = onText;
  onText = (text) => { spoke = true; say(text); };
  const reader = response.body.getReader(), decoder = new TextDecoder();
  let buffer = "";
  try {
    for (;;) {
      // 끝났다고 알린 뒤에도 연결을 닫지 않는 업체가 있다. 끝 표시가 오면 바로, 답만 끝났으면 사용량을 잠깐 기다렸다가 마친다.
      let timer;
      const late = result.stop && result.stop !== "interrupted" ? [new Promise((end) => { timer = setTimeout(end, 3000, { done: true }); })] : [];
      const { done, value } = await Promise.race([reader.read(), ...late]).finally(() => clearTimeout(timer));
      buffer += done ? decoder.decode() + "\n" : decoder.decode(value, { stream: true });
      const lines = buffer.split(/\r?\n/);
      buffer = lines.pop();
      for (const line of lines) if (line.startsWith("data:")) handle(line.slice(5).trim());
      if (done || finished) { reader.cancel().catch(() => {}); break; }
    }
  } catch (error) {
    signal?.throwIfAborted();
    if (error instanceof ApiError) { reader.cancel().catch(() => {}); throw error; }
    reader.cancel().catch(() => {});
    result.stop = "interrupted";
  }
  return result;
}

/** action: "key"(키 확인), "credit"(충전), "limit"(하루 상한), "model"(다른 모델), "wait"(잠시 뒤), "network" */
export class ApiError extends Error {
  constructor(message, { status = 0, code = null, reason = null, action }) {
    super(message);
    Object.assign(this, { name: "ApiError", status, code, reason, action });
  }
}

async function toError(response) {
  const text = await response.text().catch(() => "");
  let body = null;
  try { body = JSON.parse(text); } catch { /* JSON이 아닌 오류도 있다. */ }
  const detail = body?.detail ?? body?.error ?? {};
  const info = { status: response.status, code: detail.code ?? null, reason: detail.data?.reason ?? null };
  const said = String(detail.message ?? (typeof detail === "string" ? detail : text)).slice(0, 200);
  const make = (message, action) => new ApiError(said ? `${message} (${said})` : message, { ...info, action });
  // Google은 틀린 키를 401이 아니라 400으로 알린다.
  if (response.status === 400 && /api key/i.test(said)) return make("API 키를 확인해 주세요.", "key");
  switch (response.status) {
    case 401: return make("API 키를 확인해 주세요.", "key");
    case 402: return make("크레딧이 부족합니다.", "credit");
    case 403: return make("이 모델을 쓸 권한이 없거나 접속이 제한되었습니다.", "model");
    case 429: return make("요청이 너무 많습니다.", "wait");
    default: return make(`서버 오류 ${response.status}`, "model");
  }
}

const defaultSleep = (ms, signal) => new Promise((resolve, reject) => {
  const stop = () => { clearTimeout(timer); reject(signal.reason); };
  const timer = setTimeout(() => { signal?.removeEventListener("abort", stop); resolve(); }, ms);
  signal?.addEventListener("abort", stop, { once: true });
});

/** 모델별로 통한 추론 값의 순서. */
const accepted = new Map();
/** 어떤 값으로도 거절한 모델과 그 시각. 한동안은 쪽마다 모든 값을 다시 보내지 않고 한 번만 물어본다. */
const rejected = new Map();
const REJECTED_FOR = 10 * 60_000;
/** 요청 값을 바꿔도 풀리지 않는 거절: 없는 모델, 막힌 모델, 내용 정책, 너무 긴 글. */
const FINAL = /model.{0,3}not.{0,3}(found|available|allowed|supported|exist)|(unknown|invalid|no such).{0,3}model|model.{0,80}(does not exist|not found|unavailable|not available)|content.{0,3}policy|context.{0,3}length/i;

/** 요청을 보내고(body가 없으면 GET) read로 답을 읽는다. 다시 해 볼 만한 오류만 재시도하고, 나머지는 ApiError로 알린다. */
export async function send(request, { fetch = globalThis.fetch, sleep = defaultSleep, signal, trace = () => {}, timeout = 60_000, read = (response) => response.json() } = {}) {
  const bodies = request.bodies ?? [request.body], memo = `${request.url} ${request.body?.model ?? ""} ${bodies.length}`;
  let variant = Math.min(accepted.get(memo) ?? 0, bodies.length - 1), body = bodies[variant];
  let serverRetries = 0, waits = 0, lowered = false;
  for (;;) {
    signal?.throwIfAborted();
    let error;
    try {
      const limit = AbortSignal.timeout(timeout);
      const response = await fetch(request.url, {
        method: body ? "POST" : "GET", headers: request.headers, body: body && JSON.stringify(body), ...(request.redirect ? { redirect: request.redirect } : {}), signal: signal ? AbortSignal.any([signal, limit]) : limit,
      });
      if (response.ok) {
        if (variant) accepted.set(memo, variant);
        rejected.delete(memo);
        return await read(response);
      }
      error = await toError(response);
      trace({ status: error.status, message: error.message });
      if (error.status === 429 && waits < 4) {
        const seconds = Number(response.headers.get("Retry-After")) || 2 ** (waits + 2);
        waits += 1;
        await sleep(Math.min(seconds, 60) * 1000, signal);
        continue;
      }
    } catch (cause) {
      signal?.throwIfAborted();
      error = cause instanceof ApiError ? cause : new ApiError(cause?.name === "TimeoutError" ? "응답이 너무 늦습니다." : `연결에 실패했습니다. (${cause?.message ?? cause})`, { action: "network" });
      trace({ status: error.status, message: error.message });
    }
    // 6010: 잔액은 있지만 max_tokens만큼 예약할 수 없는 경우. 한 번만 줄여 본다.
    if (error.status === 402 && String(error.code) === "6010" && !lowered) {
      lowered = true;
      body = halveMaxTokens(body);
      continue;
    }
    // 모델이 추론 값을 받지 않으면 다음 값으로 다시 보낸다. 통한 값은 기억해 다음 쪽부터 바로 쓴다.
    if ([400, 422].includes(error.status) && error.action !== "key" && !FINAL.test(`${error.code} ${error.message}`)) {
      // 길이 제한의 이름이 문제라고 알려 주면 새 이름을 쓰는 요청으로 바로 간다.
      const renamed = /max_tokens/i.test(error.message) && body?.max_tokens ? bodies.findIndex((b, i) => i > variant && b.max_completion_tokens) : -1;
      const next = renamed > 0 ? renamed : variant + 1, known = Date.now() - (rejected.get(memo) ?? -Infinity) < REJECTED_FOR;
      if (next < bodies.length && !known) {
        variant = next;
        body = bodies[variant];
        continue;
      }
      if (!known && bodies.length > 1) rejected.set(memo, Date.now());
    }
    if ((error.status >= 500 || error.action === "network") && serverRetries < 2) {
      serverRetries += 1;
      await sleep(1000 * serverRetries, signal);
      continue;
    }
    throw error;
  }
}

function halveMaxTokens(body) {
  if (body.generationConfig) {
    return { ...body, generationConfig: { ...body.generationConfig, maxOutputTokens: Math.floor(body.generationConfig.maxOutputTokens / 2) } };
  }
  return { ...body, max_tokens: Math.floor(body.max_tokens / 2) };
}
