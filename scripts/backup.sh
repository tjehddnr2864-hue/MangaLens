#!/bin/bash
# 프로젝트를 압축 파일 하나로 만든다. Google Drive에는 이 파일을 올린다.
# 다시 만들거나 받을 수 있는 것(build, .build, out, vendor)과 시험용 만화 이미지는 뺀다. vendor를 받는 방법은 MangaCore/README.md에 있다.
set -euo pipefail
cd "$(dirname "$0")/../.."
OUT="$PWD/mangalens/build/backup"
ZIP="$OUT/MangaLens-$(date +%Y-%m-%d-%H%M%S).zip"
mkdir -p "$OUT"
FILES=(mangalens)
for file in .claude/launch.json CLAUDE.md; do [ -f "$file" ] && FILES+=("$file"); done
zip -qr -X "$ZIP" "${FILES[@]}" \
  -x 'mangalens/build/*' 'mangalens/MangaCore/.build/*' 'mangalens/out/*' 'mangalens/vendor/*' 'mangalens/samples/real/*.png' '*.DS_Store' '*/xcuserdata/*'
unzip -tq "$ZIP" > /dev/null
echo "$ZIP"
