#!/bin/bash
# 케이블로 연결한 iPhone에 앱을 빌드해 설치한다. 무료 계정의 앱은 7일 뒤 만료되며, 실행할 때마다 7일을 새로 받는다.
# 준비: Xcode 설정의 계정 탭에 Apple 계정 추가, iPhone의 개발자 모드 켜기
set -euo pipefail
cd "$(dirname "$0")/.."

TEAM=$(security find-certificate -c "Apple Development" -p | openssl x509 -noout -subject -nameopt multiline \
  | awk -F' = ' '/organizationalUnitName/ {print $2; exit}')
[ -n "$TEAM" ] || { echo "Apple Development 인증서가 없습니다. Xcode 설정의 계정 탭에서 Apple 계정을 추가하세요."; exit 1; }

LIST=$(mktemp)
ASIDE=() # 치워 둔 서명 파일의 원래 위치
finish() {
  rm -f "$LIST"
  # 설치를 마치지 못했으면 치워 둔 서명 파일을 되돌린다.
  for file in ${ASIDE[@]+"${ASIDE[@]}"}; do
    [ -f "$KEEP/${file##*/}" ] && mv -n "$KEEP/${file##*/}" "$file"
  done
  return 0
}
trap finish EXIT
find_iphone() {
  xcrun devicectl list devices --json-output "$LIST" > /dev/null
  python3 - "$LIST" <<'PY'
import json, sys
for d in json.load(open(sys.argv[1]))["result"]["devices"]:
    hardware = d["hardwareProperties"]
    if hardware.get("deviceType") == "iPhone" and hardware.get("reality") == "physical" and d["connectionProperties"].get("tunnelState") != "unavailable":
        print(hardware["udid"], d["deviceProperties"].get("developerModeStatus", "unknown"))
        break
PY
}
read -r DEVICE MODE <<< "$(find_iphone)"
[ -n "$DEVICE" ] || { echo "연결된 iPhone이 없습니다. 케이블로 연결하고 잠금을 푼 뒤 다시 실행하세요."; exit 1; }
# 목록에는 지난번 연결 때의 상태가 남아 있다. 기기에 한 번 연결한 뒤 다시 읽어야 지금 상태가 나온다.
xcrun devicectl device info lockState --device "$DEVICE" --timeout 30 > /dev/null 2>&1 || true
read -r DEVICE MODE <<< "$(find_iphone)"
[ -n "$DEVICE" ] || { echo "iPhone과 연결이 끊겼습니다. 케이블을 확인하고 다시 실행하세요."; exit 1; }
[ "$MODE" != "disabled" ] || { echo "iPhone의 개발자 모드가 꺼져 있습니다. 설정 > 개인정보 보호 및 보안 > 개발자 모드를 켜고 재시동한 뒤 다시 실행하세요."; exit 1; }

node scripts/build_content.mjs
LOG=build/install_iphone.log
mkdir -p build
# 앱 ID는 전 세계에서 하나여야 하므로 팀 ID를 붙인다.
MANGA_ID="com.mangalens.$(echo "$TEAM" | tr '[:upper:]' '[:lower:]')"

# Xcode는 기한이 남은 서명 파일을 다시 쓴다. 이 앱의 것만 치워 두면 새로 발급받아 기한이 7일로 늘어난다.
expiry() { security cms -D -i "$1" 2> /dev/null | plutil -extract ExpirationDate raw -; }
KEEP="$PWD/build/old_profiles"
mkdir -p "$KEEP"
for file in "$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"/*.mobileprovision; do
  [ -f "$file" ] || continue
  id=$(security cms -D -i "$file" 2> /dev/null | plutil -extract Entitlements.application-identifier raw - 2> /dev/null) || continue
  if [ "$id" = "$TEAM.$MANGA_ID" ] || [ "$id" = "$TEAM.$MANGA_ID.Extension" ]; then
    ASIDE+=("$file")
    mv "$file" "$KEEP/"
  fi
done

echo "빌드하는 중입니다. (1~2분)"
if ! xcodebuild -project MangaLens/MangaLens.xcodeproj -scheme "MangaLens (iOS)" -configuration Debug -destination "id=$DEVICE" \
  -derivedDataPath build/ios -allowProvisioningUpdates CODE_SIGN_STYLE=Automatic DEVELOPMENT_TEAM="$TEAM" \
  MANGA_ID="$MANGA_ID" \
  SWIFT_OPTIMIZATION_LEVEL=-O SWIFT_COMPILATION_MODE=wholemodule GCC_OPTIMIZATION_LEVEL=2 build > "$LOG" 2>&1; then
  grep -E "error:" "$LOG" | sort -u | head
  echo "빌드 실패. 서명 파일은 원래대로 되돌립니다. 인터넷 연결과 Xcode의 계정 로그인을 확인하세요. 전체 기록: $LOG"
  exit 1
fi
APP="build/ios/Build/Products/Debug-iphoneos/MangaLens.app"
xcrun devicectl device install app --device "$DEVICE" "$APP"
ASIDE=() # 새 서명 파일로 설치했으므로 되돌리지 않는다.
# 앱과 확장 중 먼저 끝나는 날짜를 알려 준다.
UNTIL=$(for file in "$APP/embedded.mobileprovision" "$APP"/PlugIns/*/embedded.mobileprovision; do expiry "$file"; done | sort | head -1)
echo "만료 시각: $(date -r "$(date -j -u -f %Y-%m-%dT%H:%M:%SZ "$UNTIL" +%s)" '+%Y년 %m월 %d일 %H:%M')"
echo "설치했습니다. iPhone의 설정 > 앱 > Safari > 확장 프로그램에서 MangaLens를 켜세요."
