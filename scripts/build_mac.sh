#!/bin/bash
# Mac용 앱을 이 Mac의 Apple Development 인증서로 서명해 빌드하고, 응용 프로그램 폴더에 설치해 Safari에 등록한다.
set -euo pipefail
cd "$(dirname "$0")/.."

# 인증서의 조직 단위(OU)가 팀 ID다.
TEAM=$(security find-certificate -c "Apple Development" -p | openssl x509 -noout -subject -nameopt multiline \
  | awk -F' = ' '/organizationalUnitName/ {print $2; exit}')
[ -n "$TEAM" ] || { echo "Apple Development 인증서가 없습니다. Xcode 설정의 계정 탭에서 Apple 계정을 추가하세요."; exit 1; }

# content script는 모듈을 쓸 수 없어 한 파일로 합친다.
node scripts/build_content.mjs

# 다른 회사 서명이 붙은 라이브러리는 확장이 불러올 수 없으므로 우리 인증서로 다시 서명한다.
RUNTIME=build/runtime/libonnxruntime.1.dylib
if [ ! -f "$RUNTIME" ]; then
  mkdir -p build/runtime
  cp vendor/onnxruntime/lib/libonnxruntime.1.32.0.dylib "$RUNTIME"
  codesign --force --sign "Apple Development" "$RUNTIME"
fi

LOG=build/build_mac.log
mkdir -p build
if ! xcodebuild -project MangaLens/MangaLens.xcodeproj -scheme "MangaLens (macOS)" -configuration Debug \
  -derivedDataPath build CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="Apple Development" DEVELOPMENT_TEAM="$TEAM" \
  CURRENT_PROJECT_VERSION="$(date +%Y%m%d.%H%M)" SWIFT_OPTIMIZATION_LEVEL=-O SWIFT_COMPILATION_MODE=wholemodule GCC_OPTIMIZATION_LEVEL=2 \
  build > "$LOG" 2>&1; then
  grep -E "error:|errSec" "$LOG" | sort -u | head
  echo "빌드 실패. 전체 기록: $LOG"
  exit 1
fi

BUILT="$PWD/build/Build/Products/Debug/MangaLens.app"
APP="/Applications/MangaLens.app"
codesign --verify --deep --strict "$BUILT"
pkill -x MangaLens || true
sleep 1

# 같은 확장이 여러 곳에 등록되어 있으면 Safari가 옛것을 쓸 수 있다. 모두 등록을 풀고 한 곳에만 둔다.
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
registered() { pluginkit -mADvvv -p com.apple.Safari.web-extension 2> /dev/null | sed -n 's/^[[:space:]]*Path = \(.*\/MangaLens Extension\.appex\)$/\1/p'; }
registered | while IFS= read -r extension; do
  pluginkit -r "$extension" || true
  "$LSREGISTER" -u "${extension%/Contents/PlugIns/*}" > /dev/null 2>&1 || true
done
rm -rf "/Applications/MangaLens.app"
mv "$BUILT" "$APP"
"$LSREGISTER" -f "$APP"
pluginkit -a "$APP/Contents/PlugIns/MangaLens Extension.appex"
open -g "$APP"
sleep 2
FOUND=$(registered)
[ "$FOUND" = "$APP/Contents/PlugIns/MangaLens Extension.appex" ] || { echo "등록을 확인하지 못했습니다. 지금 등록된 위치:"; echo "${FOUND:-없음}"; exit 1; }
echo "설치를 마쳤습니다: $APP"
echo "Safari를 완전히 종료했다가 다시 열고, 설정 > 확장 프로그램에서 MangaLens를 켜세요."
