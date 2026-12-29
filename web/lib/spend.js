// 오늘 쓴 비용과 하루 상한. 달러로 센다.

/** 이 기기의 날짜. 자정에 0으로 돌아간다. */
export const dayOf = (now = new Date()) => `${now.getFullYear()}-${String(now.getMonth() + 1).padStart(2, "0")}-${String(now.getDate()).padStart(2, "0")}`;
const empty = (date) => ({ date, usd: 0, unknown: 0 });

/** storage는 browser.storage.local이다. background가 다시 떠도 이어서 센다. */
export function createSpend(storage, clock = () => new Date()) {
  let state = null, writing = Promise.resolve();
  const current = () => {
    const today = dayOf(clock());
    if (state?.date !== today) state = empty(today);
    return state;
  };
  const load = async () => {
    if (!state) {
      const saved = (await storage.get("spent")).spent;
      if (saved) state = { date: saved.date, usd: Number(saved.usd) || 0, unknown: Number(saved.unknown) || 0 };
    }
    return { ...current() };
  };
  return {
    load,
    /** 이 설정으로 한 쪽을 처리하는 동안 쓸 도구. total에는 이 쪽에서 쓴 비용이 쌓인다. load를 먼저 불러야 한다. */
    meter(settings) {
      const total = { usd: 0, unknown: 0 };
      return {
        total,
        allow(_provider) {
          const limit = settings.dailyUsd;
          return !limit || current().usd < limit;
        },
        add(_model, cost) {
          const name = cost === null ? "unknown" : "usd";
          for (const sum of [total, current()]) sum[name] += cost ?? 1;
          const copy = { ...state };
          writing = writing.then(() => storage.set({ spent: copy })).catch(() => {});
        },
      };
    },
    saved: () => writing,
  };
}
