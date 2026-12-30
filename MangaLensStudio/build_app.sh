#!/bin/bash
# MangaLensStudio.app 번들을 빌드하고 ONNX 모델과 런타임을 함께 묶는다.
set -euo pipefail
cd "$(dirname "$0")"
ROOT="$PWD/.."

swift build -c release

APP="$ROOT/build/MangaLensStudio.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"

cp ".build/release/MangaLensStudio" "$APP/Contents/MacOS/MangaLensStudio"
cp "$ROOT/vendor/detector/detector-v4-s_int8.onnx" "$APP/Contents/Resources/detector-v4-s_int8.onnx"
if [ -f "Resources/AppIcon.icns" ]; then
  cp "Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
fi
cp "$ROOT/vendor/onnxruntime/lib/libonnxruntime.1.32.0.dylib" "$APP/Contents/Frameworks/libonnxruntime.1.dylib"

install_name_tool -id "@rpath/libonnxruntime.1.dylib" "$APP/Contents/Frameworks/libonnxruntime.1.dylib"
install_name_tool -add_rpath "@executable_path/../Frameworks" "$APP/Contents/MacOS/MangaLensStudio" 2>/dev/null || true

APP_VERSION="$(node -p 'JSON.parse(require("fs").readFileSync(process.argv[1],"utf8")).version' "$ROOT/web/manifest.json" 2>/dev/null || echo "0.8.4")"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>ko</string>
    <key>CFBundleExecutable</key>
    <string>MangaLensStudio</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.mangalens.studio</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>MangaLens Studio</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${APP_VERSION}</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>26.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
PLIST

codesign --force --deep --sign - "$APP"
echo "빌드 완료: $APP"
echo "실행: open \"$APP\""
