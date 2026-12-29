// 한 번 번역한 쪽의 글을 기기에 남긴다. 이미지는 저장하지 않고, 이미지에서 계산한 해시로만 찾는다.
const LIMIT = 4000; // 이보다 많아지면 오래된 것부터 지운다.

async function digest(text) {
  const bytes = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(text));
  return [...new Uint8Array(bytes)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

/** 글자 읽기와 번역을 따로 찾는다. 번역 모델이나 용어집만 바꾸면 Vision 결과는 그대로 쓴다. */
export async function cacheKeys(image, settings, glossary = "") {
  const { language, reader, provider, visionModel, level, area, resize } = settings;
  const picture = await digest(image), reading = [picture, language, reader, ...(reader === "device" ? [] : [provider, visionModel, level, area, resize])];
  const { translationProvider, translationModel, fallbackProvider, fallbackModel } = settings;
  return {
    vision: `vision ${await digest(JSON.stringify(reading))}`,
    lines: `lines ${await digest(JSON.stringify([...reading, translationProvider, translationModel, fallbackProvider, fallbackModel, glossary]))}`,
  };
}

const done = (request) => new Promise((resolve, reject) => {
  request.onsuccess = () => resolve(request.result);
  request.onerror = () => reject(request.error);
});

/** 저장소를 쓸 수 없으면(개인정보 보호 브라우징 등) 캐시 없이 동작한다. */
export function openCache(factory = globalThis.indexedDB) {
  let opening = null;
  const store = async (mode) => {
    opening ??= (async () => {
      const request = factory.open("mangalens", 1);
      request.onupgradeneeded = () => request.result.createObjectStore("pages", { keyPath: "key" }).createIndex("at", "at");
      return done(request);
    })();
    try {
      return (await opening).transaction("pages", mode).objectStore("pages");
    } catch (error) {
      opening = null;
      throw error;
    }
  };
  return {
    async get(key) {
      try { return (await done((await store("readonly")).get(key)))?.value ?? null; } catch { return null; }
    },
    async put(key, value) {
      try {
        await done((await store("readwrite")).put({ key, value, at: Date.now() }));
        const extra = (await done((await store("readonly")).count())) - LIMIT;
        if (extra <= 0) return;
        const old = await done((await store("readonly")).index("at").getAllKeys(null, extra + 200));
        const pages = await store("readwrite");
        for (const name of old) pages.delete(name);
      } catch { /* 저장하지 못해도 번역은 계속한다. */ }
    },
    async count() {
      try { return await done((await store("readonly")).count(IDBKeyRange.bound("lines ", "lines ~"))); } catch { return 0; }
    },
    async clear() { await done((await store("readwrite")).clear()); },
  };
}
