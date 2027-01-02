#!/bin/bash
# 배포용 아티팩트 일괄 빌드 및 패키징 스크립트 (../dist/ 에 생성)
# - Mac Safari 확장프로그램 설치 및 소스 패키지 (MangaLens-Mac-Package.zip)
# - iOS 미서명 IPA 및 Windows 사이드로딩 패키지 (MangaLens-iOS-Unsigned.ipa, MangaLens-Windows-Sideload-Package.zip)
# - macOS 번역·역식 앱 번들 (MangaLensStudio-macOS.zip)
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"
DIST="${DIST_DIR:-$ROOT/../dist}"
mkdir -p "$DIST"

VERSION="$(node -p 'JSON.parse(require("fs").readFileSync("web/manifest.json","utf8")).version')"
echo "==> Packaging MangaLens & MangaLensStudio v${VERSION} -> ${DIST}"

# 0. 전체 테스트 선행 검증
bash scripts/test_all.sh

# 1. Mac Safari 확장 빌드 & /Applications 설치
echo "==> [1/4] Building Mac Safari Extension"
bash scripts/build_mac.sh

# 2. MangaLensStudio.app 릴리즈 빌드
echo "==> [2/4] Building MangaLensStudio.app"
(cd MangaLensStudio && bash build_app.sh)

# 3. iOS 미서명 IPA 빌드
echo "==> [3/4] Building unsigned iOS IPA"
rm -rf build/ios_unsigned build/ipa_staging
xcodebuild -project MangaLens/MangaLens.xcodeproj \
  -scheme "MangaLens (iOS)" \
  -configuration Release \
  -sdk iphoneos \
  -destination "generic/platform=iOS" \
  -derivedDataPath build/ios_unsigned \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" \
  SWIFT_OPTIMIZATION_LEVEL=-O SWIFT_COMPILATION_MODE=wholemodule GCC_OPTIMIZATION_LEVEL=2 \
  build > build/ios_unsigned.log 2>&1 || { grep -E "error:" build/ios_unsigned.log | head -n 20; exit 1; }
mkdir -p build/ipa_staging/Payload
cp -R "build/ios_unsigned/Build/Products/Release-iphoneos/MangaLens.app" build/ipa_staging/Payload/
rm -f "$DIST/MangaLens-iOS-Unsigned.ipa" "$DIST/MangaLens-Mac-Package.zip" "$DIST/MangaLens-Windows-Sideload-Package.zip" "$DIST/MangaLensStudio-macOS.zip"
(cd build/ipa_staging && zip -qry "$DIST/MangaLens-iOS-Unsigned.ipa" Payload)

# 4. OS별 배포 패키지 생성
echo "==> [4/4] Archiving OS release packages"
rm -rf "$DIST/.staging_mac" "$DIST/.staging_studio"
mkdir -p "$DIST/.staging_mac/mangalens"
rsync -a \
  --exclude='.git' \
  --exclude='build' \
  --exclude='.build' \
  --exclude='.swiftpm' \
  --exclude='out' \
  --exclude='samples/real' \
  --exclude='.DS_Store' \
  --exclude='xcuserdata' \
  --exclude='*_result.json' \
  --exclude='scripts/cost_test.mjs' \
  "$ROOT/" "$DIST/.staging_mac/mangalens/"
[ -f "$DIST/INSTALL_GUIDE.txt" ] && cp "$DIST/INSTALL_GUIDE.txt" "$DIST/.staging_mac/INSTALL_GUIDE.txt"
(cd "$DIST/.staging_mac" && zip -qry "$DIST/MangaLens-Mac-Package.zip" mangalens $( [ -f INSTALL_GUIDE.txt ] && echo INSTALL_GUIDE.txt ))
rm -rf "$DIST/.staging_mac"

(cd "$DIST" && zip -qry "$DIST/MangaLens-Windows-Sideload-Package.zip" MangaLens-iOS-Unsigned.ipa $( [ -f INSTALL_GUIDE.txt ] && echo INSTALL_GUIDE.txt ))

mkdir -p "$DIST/.staging_studio"
cp -R "$ROOT/build/MangaLensStudio.app" "$DIST/.staging_studio/"
[ -f "$DIST/INSTALL_GUIDE.txt" ] && cp "$DIST/INSTALL_GUIDE.txt" "$DIST/.staging_studio/INSTALL_GUIDE.txt"
ditto -c -k --sequesterRsrc "$DIST/.staging_studio" "$DIST/MangaLensStudio-macOS.zip"
rm -rf "$DIST/.staging_studio"

if [ -d "$ROOT/../MangaLensInstaller" ]; then
  echo "==> [5/5] Building & archiving MangaLensInstaller.app"
  (cd "$ROOT/../MangaLensInstaller" && swift test && bash build_app.sh)
  rm -rf "$DIST/MangaLensInstaller-macOS.zip" "$DIST/.staging_installer"
  mkdir -p "$DIST/.staging_installer"
  cp -R "$ROOT/../MangaLensInstaller/build/MangaLensInstaller.app" "$DIST/.staging_installer/"
  [ -f "$DIST/INSTALL_GUIDE.txt" ] && cp "$DIST/INSTALL_GUIDE.txt" "$DIST/.staging_installer/INSTALL_GUIDE.txt"
  ditto -c -k --sequesterRsrc "$DIST/.staging_installer" "$DIST/MangaLensInstaller-macOS.zip"
  rm -rf "$DIST/.staging_installer"
fi

ls -lh "$DIST"/MangaLens-*.zip "$DIST"/MangaLens-iOS-Unsigned.ipa "$DIST"/MangaLensStudio-macOS.zip $( [ -f "$DIST/MangaLensInstaller-macOS.zip" ] && echo "$DIST/MangaLensInstaller-macOS.zip" )
