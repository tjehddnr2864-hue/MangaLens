// 한 쪽을 처리한다: 읽기와 지우기를 동시에, 확실한 대사는 클라우드 Vision을 기다리지 않고 먼저 번역한다.
import { ApiError } from "./request.js";
import { PROVIDERS, findModel, providerOf, translationOrder } from "./models.js";
import { LIMIT_MESSAGE, translatePage } from "./translate.js";
import { mergeVision, readRegions } from "./vision.js";

/**
 * native(요청)는 네이티브 확장의 답을, getKey(서비스)는 API 키를 돌려준다.
 * emit으로 보내는 것: {type:"read", busy, memory}, {type:"vision", results}, {type:"erased", width, height, regions}, {type:"line", id, n, text, ko}, {type:"notice", action, message}
 * light면 기기에서 할 일을 차례로 하고 메모리를 덜 쓴다.
 * 도중에 끊긴 쪽을 이어서 할 때는 known(이미 번역한 [{n, ja, ko}])과 seen(전에 받은 vision 결과)을 넘긴다. 받은 것은 다시 요청하지 않는다.
 * cached: 전에 저장해 둔 대사 [{n, ja, ko, fixed}]. 화면에 보내고 다시 번역하지 않는다. fixed는 더 줄이지 않는다는 뜻이다.
 * glossary, spend는 translatePage와 같고, catalogs는 서비스별 전체 모델 목록이다.
 * 돌려주는 값: { state: "done"|"empty"|"stopped", failed: 번역하지 못한 수, lines: [{n, ja, ko, fixed}], reason: 멈춘 이유, ms }
 */
export async function processPage({ image, settings, native, getKey, emit, previous = [], light = false, known = [], seen = null, cached = [], glossary, spend, catalogs = {}, signal, options = {} }) {
  const started = Date.now(), ms = {}, { language, reader } = settings;
  const mark = (name) => { ms[name] ??= Date.now() - started; };
  options = { ...options, signal };
  const erase = () => native({ action: "erase", image, light }).then((reply) => {
    signal?.throwIfAborted();
    mark("erased");
    emit({ type: "erased", ...reply });
  });
  let erasing = light ? null : erase();
  erasing?.catch(() => {}); // 아래에서 기다릴 때 던진다.

  const page = await native({
    action: "read", image, light, language, wholePage: settings.area === "page", resize: settings.resize,
    sheet: { hybrid: "needed", cloud: "all", device: "none" }[reader],
  });
  signal?.throwIfAborted();
  mark("read");
  emit({ type: "read", busy: page.busy ?? false, memory: page.memory ?? null });
  const { regions, sheet } = page;
  const certain = regions.filter((r) => !r.weak && r.source && (reader === "device" || !r.needsVision));
  if (!regions.some((r) => !r.weak)) return { state: "empty", failed: 0, lines: [], ms };

  if (!erasing) {
    erasing = erase();
    erasing.catch(() => {});
  }

  const models = translationOrder(settings, catalogs), [main] = models;
  if (!main) throw new ApiError("먼저 팝업의 ‘API 연결’에서 API를 연결해 주세요.", { action: "key" });
  const service = providerOf(main);
  const keys = { [service]: await getKey(service) };
  if (!keys[service]) throw new ApiError(`${PROVIDERS[service].name} 키를 먼저 저장해 주세요.`, { action: "key" });
  // 2차 모델의 서비스에 키가 없으면 거절된 대사는 원문으로 둔다.
  for (const model of models) keys[providerOf(model)] ??= await getKey(providerOf(model));
  const byNumber = new Map(regions.map((r) => [r.order, r])), done = new Map(known.map(({ n, ja, ko }) => [n, { ja, ko }])), refused = new Set();
  let stopped = null;
  for (const { n, ja, ko, fixed } of cached) {
    if (!byNumber.has(n) || done.has(n)) continue;
    done.set(n, { ja, ko, fixed });
    mark("firstLine");
    emit({ type: "line", id: byNumber.get(n).id, n, text: ja, ko, fixed });
  }

  const calls = [];
  let problem = null; // 고른 모델이 실패한 까닭
  const translate = async (merged) => {
    const wanted = merged.filter((r) => r.translate && r.source);
    const lines = wanted.map((r) => ({ n: r.order, kind: r.kind, text: r.source, ...(done.has(r.order) ? { ko: done.get(r.order).ko } : {}) }));
    const ask = lines.filter((line) => !done.has(line.n) && !refused.has(line.n)).map((line) => line.n);
    if (!ask.length || stopped) return;
    const answer = await translatePage({
      keys, lines, ask, language, models, previous: previous.map(({ ja, ko }) => ({ ja, ko })), glossary, spend, options,
      onLine: (n, ko) => {
        const text = lines.find((line) => line.n === n).text;
        done.set(n, { ja: text, ko });
        mark("firstLine");
        emit({ type: "line", id: byNumber.get(n).id, n, text, ko });
      },
    });
    calls.push(...answer.calls);
    if (answer.stopped) {
      stopped = answer.stopped;
      emit({ type: "notice", ...stopped });
    }
    // 고른 모델이 고장 난 것을 모른 채 다른 모델의 요금을 내지 않게 알린다.
    const broken = !stopped && answer.calls.find((call) => call.asked === main.id && call.error);
    const others = [...new Set(answer.calls.filter((call) => call.asked !== main.id && call.got).map((call) => call.asked))];
    problem ??= broken?.error ?? null;
    if (broken) emit({ type: "notice", action: "model", message: others.length ? `${main.name}이(가) 실패해 ${others.join(", ")}(으)로 번역했습니다. ${broken.error}` : `${main.name}이(가) 번역하지 못했습니다. ${broken.error}` });
    // 모든 모델이 실패한 대사는 다음 묶음에서 다시 묻지 않는다.
    for (const n of answer.failed) refused.add(n);
  };

  const look = async () => {
    if (seen) return new Map(seen);
    if (!sheet || reader === "device") return new Map();
    if (!settings.provider || !PROVIDERS[settings.provider]) return new Map();
    try {
      const visionKey = await getKey(settings.provider);
      if (!visionKey) throw new ApiError("클라우드 Vision의 API 키가 없습니다.", { action: "key" });
      if (spend && !spend.allow(settings.provider)) throw new ApiError(LIMIT_MESSAGE, { action: "limit" });
      const answer = await readRegions({
        provider: settings.provider, key: visionKey, model: findModel(settings.provider, settings.visionModel, "vision", catalogs[settings.provider]), spend, level: settings.level, language, image: sheet, numbers: sheet.numbers, options,
      });
      emit({ type: "vision", results: [...answer.results] });
      return answer.results;
    } catch (error) {
      if (!(error instanceof ApiError)) throw error;
      // 기기에서 읽은 글자로 계속한다.
      emit({ type: "notice", action: error.action, message: `글자 확인을 건너뛰었습니다. ${error.message}` });
      return new Map();
    }
  };

  const [results] = await Promise.all([look().then((r) => { mark("vision"); return r; }), translate(mergeVision(certain, new Map()))]);
  await translate(mergeVision(regions, results));
  const failed = refused.size;
  await erasing;
  mark("total");
  const order = [...done.keys()].sort((a, b) => a - b);
  return { state: stopped ? "stopped" : done.size || failed ? "done" : "empty", failed, lines: order.map((n) => ({ n, ...done.get(n) })), reason: stopped?.action ?? null, ms, calls, problem, used: [...new Set(calls.filter((call) => call.got).map((call) => call.asked))] };
}
