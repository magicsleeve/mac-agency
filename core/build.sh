#!/bin/bash
# Swift 패키지의 실행 파일 하나를 빌드한다 (app/package.sh가 앱에 넣는다).
#   MACAGENCY_PRODUCT=<제품>  macagency-hook(기본) 또는 macagency-cli. 결과: core/.build/<제품>
#   MACAGENCY_UNIVERSAL=1  Apple Silicon·Intel 둘 다 (Command Line Tools만으로는 --arch 여러 개를 못 써서 따로 빌드해 합친다)
#   MACAGENCY_OUT=<파일>   결과 경로
set -euo pipefail
cd "$(dirname "$0")"
PRODUCT="${MACAGENCY_PRODUCT:-macagency-hook}"
OUT="${MACAGENCY_OUT:-$(pwd)/.build/$PRODUCT}"
mkdir -p "$(dirname "$OUT")"
if [ -n "${MACAGENCY_UNIVERSAL:-}" ]; then
    for ARCH in arm64 x86_64; do
        swift build -c release --product "$PRODUCT" --triple "$ARCH-apple-macosx13.0" >/dev/null
    done
    lipo -create ".build/arm64-apple-macosx/release/$PRODUCT" ".build/x86_64-apple-macosx/release/$PRODUCT" \
        -output "$OUT.tmp"
else
    swift build -c release --product "$PRODUCT" >/dev/null
    cp ".build/release/$PRODUCT" "$OUT.tmp"
fi
codesign --force --sign - "$OUT.tmp" 2>/dev/null
mv -f "$OUT.tmp" "$OUT"  # 실행 중인 훅이 있어도 새 파일로 바꿔 끼운다
echo "built $OUT"
