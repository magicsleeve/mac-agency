#!/bin/bash
# Swift 훅(macagency-hook)을 빌드한다. 결과: core/.build/macagency-hook (설치된 훅이 이 경로를 가리킨다)
#   MACAGENCY_UNIVERSAL=1  Apple Silicon·Intel 둘 다 (Command Line Tools만으로는 --arch 여러 개를 못 써서 따로 빌드해 합친다)
#   MACAGENCY_OUT=<파일>   결과 경로
set -euo pipefail
cd "$(dirname "$0")"
OUT="${MACAGENCY_OUT:-$(pwd)/.build/macagency-hook}"
mkdir -p "$(dirname "$OUT")"
if [ -n "${MACAGENCY_UNIVERSAL:-}" ]; then
    for ARCH in arm64 x86_64; do
        swift build -c release --product macagency-hook --triple "$ARCH-apple-macosx13.0" >/dev/null
    done
    lipo -create .build/arm64-apple-macosx/release/macagency-hook .build/x86_64-apple-macosx/release/macagency-hook \
        -output "$OUT.tmp"
else
    swift build -c release --product macagency-hook >/dev/null
    cp .build/release/macagency-hook "$OUT.tmp"
fi
codesign --force --sign - "$OUT.tmp" 2>/dev/null
mv -f "$OUT.tmp" "$OUT"  # 실행 중인 훅이 있어도 새 파일로 바꿔 끼운다
echo "built $OUT"
