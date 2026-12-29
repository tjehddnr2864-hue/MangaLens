#!/usr/bin/env node
// 실제 만화 이미지(들)로 MangaLens 번역 파이프라인의 토큰 소모량과 페이지당 비용을 측정한다.
// API 키는 화면에 보이지 않게 입력받으며 어디에도 저장하지 않는다.
//
// 사용법:
//   node scripts/cost_test.mjs <이미지폴더 또는 이미지파일들...> [옵션]
//
// 옵션:
//   --url <주소>          API 엔드포인트 (기본: https://nano-gpt.com/api/v1/chat/completions)
//   --model <모델ID>      번역 모델 ID (기본: arnict/deepseek-v4.1-flash-1214-uncensored)
//   --price <입력,출력>   100만 토큰당 달러 단가 (예: 0.14,0.28). 생략하면 모델 목록에서 자동 조회
//   --lang <ja|auto>      원문 언어 (기본: ja)
//   --vision              device 모드 대신 클라우드 Vision(동일 모델) 호출도 측정
//   --out <파일>          결과 JSON 저장 경로 (키·대사 제외, 토큰/비용 요약만 저장)
import { spawn } from "node:child_process";
import { readdir, readFile, stat, writeFile } from "node:fs/promises";
import path from "node:path";
import readline from "node:readline";
import { parseCode } from "../web/lib/custom.js";
import { costOf, findModel, useCustoms } from "../web/lib/models.js";
import { listModels } from "../web/lib/request.js";
import { translatePage } from "../web/lib/translate.js";
import { mergeVision, readRegions } from "../web/lib/vision.js";

const DEFAULT_URL = "https://nano-gpt.com/api/v1/chat/completions";
const DEFAULT_MODEL = "arnict/deepseek-v4.1-flash-1214-uncensored";
const IMAGE_EXT = /\.(png|jpe?g|webp)$/i;

const root = path.resolve(import.meta.dirname, "..");
const mangacliPath = path.join(root, "MangaCore/.build/release/mangacli");

function parseArgs(argv) {
  const opts = {
    url: DEFAULT_URL,
    model: DEFAULT_MODEL,
    price: null,
    lang: "ja",
    vision: false,
    out: null,
    inputs: [],
  };
  for (let i = 0; i < argv.length; i += 1) {
    const arg = argv[i];
    if (arg === "--url") opts.url = argv[++i];
    else if (arg === "--model") opts.model = argv[++i];
    else if (arg === "--price") {
      const [input, output] = String(argv[++i] ?? "").split(",").map(Number);
      if (!Number.isFinite(input) || !Number.isFinite(output) || input < 0 || output < 0) {
        throw new Error("--price는 100만 토큰당 입력,출력 달러 숫자여야 합니다. 예: --price 0.14,0.28");
      }
      opts.price = [input, output];
    } else if (arg === "--lang") opts.lang = argv[++i];
    else if (arg === "--vision") opts.vision = true;
    else if (arg === "--out") opts.out = argv[++i];
    else if (arg === "-h" || arg === "--help") {
      console.log(`사용법: node scripts/cost_test.mjs <이미지폴더 또는 이미지파일...> [--url 주소] [--model 모델ID] [--price 입력,출력] [--lang ja|auto] [--vision]`);
      process.exit(0);
    } else {
      opts.inputs.push(arg);
    }
  }
  return opts;
}

async function collectImages(inputs) {
  const files = [];
  for (const input of inputs) {
    const resolved = path.resolve(input);
    const info = await stat(resolved);
    if (info.isDirectory()) {
      const entries = (await readdir(resolved)).filter((name) => IMAGE_EXT.test(name)).sort();
      for (const name of entries) files.push(path.join(resolved, name));
    } else if (IMAGE_EXT.test(resolved)) {
      files.push(resolved);
    }
  }
  return files;
}

function askKey(label = "API 키 (입력해도 보이지 않습니다): ") {
  if (process.env.API_KEY) return Promise.resolve(process.env.API_KEY.trim());
  if (!process.stdin.isTTY) throw new Error("터미널에서 직접 실행하거나 API_KEY 환경변수를 지정해 주세요.");
  process.stdin.setRawMode(true).resume().setEncoding("utf8");
  process.stdout.write(label);
  return new Promise((resolve) => {
    let key = "";
    const onData = (chunk) => {
      for (const c of chunk) {
        if (c === "\u0003") {
          process.stdin.setRawMode(false);
          process.stdout.write("\n");
          process.exit(130);
        }
        if (c === "\r" || c === "\n") {
          const entered = key.replace(/\u001b\[20[01]~/g, "").trim();
          key = "";
          process.stdout.write("\n");
          if (!entered) {
            process.stdout.write(`입력된 값이 없습니다.\n${label}`);
            return;
          }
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

function startNative() {
  const tool = spawn(mangacliPath, ["serve"], { stdio: ["pipe", "pipe", "inherit"] });
  let serial = 0;
  const waiting = new Map();
  readline.createInterface({ input: tool.stdout }).on("line", (line) => {
    const reply = JSON.parse(line);
    waiting.get(reply.request)?.(reply);
    waiting.delete(reply.request);
  });
  const call = (payload) =>
    new Promise((resolve, reject) => {
      const request = String(++serial);
      waiting.set(request, (reply) => (reply.error ? reject(new Error(reply.error)) : resolve(reply)));
      tool.stdin.write(JSON.stringify({ ...payload, request }) + "\n");
    });
  const close = () => tool.kill();
  return { call, close };
}

const fmtUsd = (n) => (n === null ? "단가 없음" : `$${n < 0.01 ? n.toFixed(6) : n.toFixed(4)}`);

async function main() {
  const opts = parseArgs(process.argv.slice(2));
  if (!opts.inputs.length) {
    console.error("오류: 테스트할 이미지 폴더나 파일 경로를 입력해 주세요.");
    console.error("예시: node scripts/cost_test.mjs ./test_images");
    process.exit(1);
  }
  const images = await collectImages(opts.inputs);
  if (!images.length) {
    console.error("오류: 이미지 파일(.png, .jpg, .jpeg, .webp)을 찾지 못했습니다.");
    process.exit(1);
  }
  try {
    await stat(mangacliPath);
  } catch {
    console.error("오류: mangacli가 빌드되어 있지 않습니다. 먼저 아래 명령을 실행해 주세요:");
    console.error("  swift build -c release --package-path MangaCore");
    process.exit(1);
  }

  const { spec } = parseCode(`curl ${opts.url} -d '${JSON.stringify({ model: opts.model })}'`);
  useCustoms([spec]);
  const key = await askKey(`${spec.name} API 키 (입력해도 보이지 않습니다): `);

  let catalog = [];
  if (!opts.price) {
    try {
      catalog = await listModels(spec.id, key);
    } catch {
      // 목록 조회 실패 시 단가 없이 토큰 수만 출력
    }
  }
  const listed = catalog.find((m) => m.id === opts.model);
  const price = opts.price ?? listed?.price ?? null;
  const model = { ...findModel(spec.id, opts.model, "translation", catalog), ...(price ? { price } : {}) };

  console.log(`\n대상: ${images.length}장 | 연결: ${spec.name} | 모델: ${opts.model} | 모드: ${opts.vision ? "hybrid(Vision+번역)" : "device(Apple OCR+번역)"}`);
  console.log(`적용 단가 (100만 토큰당): ${price ? `입력 $${price[0]}, 출력 $${price[1]}` : "알 수 없음 (토큰 수만 정확히 측정)"}\n`);

  const native = startNative();
  const rows = [];
  let previous = [];

  try {
    for (const file of images) {
      const name = path.basename(file);
      const imageBase64 = (await readFile(file)).toString("base64");
      const started = Date.now();
      const page = await native.call({
        action: "read",
        image: imageBase64,
        light: false,
        language: opts.lang,
        wholePage: false,
        resize: "original",
        sheet: opts.vision ? "needed" : "none",
      });

      let visionResults = new Map();
      let visionUsage = { input: 0, output: 0, reasoning: 0, cost: 0, unknown: 0 };
      if (opts.vision && page.sheet) {
        try {
          const vAnswer = await readRegions({
            provider: spec.id,
            key,
            model,
            level: "fast",
            image: page.sheet,
            numbers: page.sheet.numbers,
            language: opts.lang,
          });
          visionResults = vAnswer.results;
          for (const call of vAnswer.calls) {
            if (!call.usage) continue;
            visionUsage.input += call.usage.input ?? 0;
            visionUsage.output += call.usage.output ?? 0;
            visionUsage.reasoning += call.usage.reasoning ?? 0;
            const c = costOf(model, call.usage);
            if (c === null) visionUsage.unknown += 1;
            else visionUsage.cost += c;
          }
        } catch (err) {
          console.log(`  [${name}] Vision 건너뜀: ${err.message}`);
        }
      }

      const merged = mergeVision(page.regions, visionResults);
      const wanted = merged.filter((r) => r.translate && r.source);
      const lines = wanted.map((r) => ({ n: r.order, kind: r.kind, text: r.source }));

      let input = visionUsage.input;
      let output = visionUsage.output;
      let reasoning = visionUsage.reasoning;
      let usd = visionUsage.cost;
      let unknown = visionUsage.unknown;
      let translated = 0;
      let failed = 0;
      let error = null;

      if (lines.length) {
        const answer = await translatePage({
          keys: { [spec.id]: key },
          lines,
          language: opts.lang,
          models: [model],
          previous,
        });
        translated = answer.results.size;
        failed = answer.failed.length;
        error = answer.stopped?.message ?? answer.calls.find((c) => c.error)?.error ?? null;
        for (const call of answer.calls) {
          if (!call.usage) continue;
          input += call.usage.input ?? 0;
          output += call.usage.output ?? 0;
          reasoning += call.usage.reasoning ?? 0;
          const c = costOf(model, call.usage);
          if (c === null) unknown += 1;
          else usd += c;
        }
        previous = [...previous, ...lines.filter((l) => answer.results.has(l.n)).map((l) => ({ ja: l.text, ko: answer.results.get(l.n).ko }))].slice(-5);
      }

      const ms = Date.now() - started;
      const pageCost = unknown > 0 && !price ? null : usd;
      rows.push({ file: name, regions: lines.length, translated, failed, input, output, reasoning, ms, usd: pageCost, error });
      console.log(
        `  ${name}: 대사 ${translated}/${lines.length} | 입력 ${input} / 출력 ${output} / 추론 ${reasoning} | ${(ms / 1000).toFixed(1)}초 | ${fmtUsd(pageCost)}${error ? ` | 오류: ${error}` : ""}`,
      );
    }
  } finally {
    native.close();
  }

  const count = rows.length;
  const sum = (pick) => rows.reduce((acc, r) => acc + (pick(r) ?? 0), 0);
  const totalIn = sum((r) => r.input);
  const totalOut = sum((r) => r.output);
  const totalReason = sum((r) => r.reasoning);
  const totalUsd = rows.every((r) => r.usd !== null) ? sum((r) => r.usd) : null;
  const avgIn = totalIn / count;
  const avgOut = totalOut / count;
  const avgReason = totalReason / count;
  const avgUsd = totalUsd === null ? null : totalUsd / count;
  const avgSec = sum((r) => r.ms) / count / 1000;

  console.log("\n=== 요약 ===");
  console.log(`총 ${count}쪽: 입력 ${totalIn} / 출력 ${totalOut} / 추론 ${totalReason} 토큰 | 총 비용 ${fmtUsd(totalUsd)}`);
  console.log(`1쪽 평균: 입력 ${Math.round(avgIn)} / 출력 ${Math.round(avgOut)} / 추론 ${Math.round(avgReason)} 토큰 | ${avgSec.toFixed(1)}초 | ${fmtUsd(avgUsd)}`);
  if (avgUsd !== null) {
    console.log(`예상 비용: 50쪽 ${fmtUsd(avgUsd * 50)} | 100쪽 ${fmtUsd(avgUsd * 100)} | 200쪽(한 권) ${fmtUsd(avgUsd * 200)}`);
  }

  if (opts.out) {
    await writeFile(opts.out, JSON.stringify({ url: opts.url, model: opts.model, price, mode: opts.vision ? "hybrid" : "device", summary: { pages: count, totalIn, totalOut, totalReason, totalUsd, avgIn, avgOut, avgReason, avgUsd, avgSec }, pages: rows }, null, 2));
    console.log(`\n결과 요약을 ${opts.out}에 저장했습니다. (API 키·대사 제외)`);
  }
}

main().catch((err) => {
  console.error(err.message ?? err);
  process.exit(1);
});
