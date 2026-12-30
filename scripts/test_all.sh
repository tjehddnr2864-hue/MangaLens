#!/bin/bash
# 전체 검증 스크립트: content.js 재생성 + JS 단위 테스트 + MangaCore 테스트 + MangaLensStudio 테스트
set -euo pipefail
cd "$(dirname "$0")/.."

echo "==> [1/4] Building web/content.js"
node scripts/build_content.mjs

echo "==> [2/4] Running Extension JS tests"
node --test test/*.test.js

echo "==> [3/4] Running MangaCore Swift tests"
swift test --package-path MangaCore

echo "==> [4/4] Running MangaLensStudio Swift tests"
swift test --package-path MangaLensStudio

echo "ALL TESTS PASSED"
