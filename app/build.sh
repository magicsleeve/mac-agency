#!/bin/bash
# 메뉴 막대 앱(core/Sources/MacAgencyApp, Swift 패키지의 MacAgency 제품)을 MacAgency.app으로 묶고 ad-hoc 서명한다.
# 저장소에서 쓰는 앱은 이 저장소의 bin/macagency를 실행하므로 저장소 경로를 Info.plist(MacAgencyRoot)에 넣는다.
#
# app/package.sh가 쓰는 환경변수:
#   MACAGENCY_OUT=<폴더>   앱을 만들 폴더 (기본: app/)
#   MACAGENCY_BUNDLE=1     내려받는 앱용: MacAgencyRoot를 넣지 않고(앱 안의 runtime을 쓴다), 서명·재시작하지 않는다
#   MACAGENCY_UNIVERSAL=1  Apple Silicon·Intel 둘 다 도는 바이너리
set -euo pipefail
cd "$(dirname "$0")"
ROOT="$(cd .. && pwd)"
OUT="${MACAGENCY_OUT:-$(pwd)}"
BUNDLE="${MACAGENCY_BUNDLE:-}"
VERSION="$(cd "$ROOT" && /usr/bin/python3 -c 'import macagency; print(macagency.__version__)')"

APP="$OUT/MacAgency.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
if [ -n "${MACAGENCY_UNIVERSAL:-}" ]; then
    # Command Line Tools만으로는 --arch 여러 개를 못 써서 따로 빌드해 합친다
    for ARCH in arm64 x86_64; do
        (cd "$ROOT/core" && swift build -c release --product MacAgency --triple "$ARCH-apple-macosx13.0" >/dev/null)
    done
    lipo -create "$ROOT/core/.build/arm64-apple-macosx/release/MacAgency" \
        "$ROOT/core/.build/x86_64-apple-macosx/release/MacAgency" -output "$APP/Contents/MacOS/MacAgency"
else
    (cd "$ROOT/core" && swift build -c release --product MacAgency >/dev/null)
    cp "$ROOT/core/.build/release/MacAgency" "$APP/Contents/MacOS/MacAgency"
fi

# 앱 아이콘: 빌드한 앱이 로봇을 그려 주면 icns로 묶는다
ICONSET="$(mktemp -d)/AppIcon.iconset"
mkdir -p "$APP/Contents/Resources"
"$APP/Contents/MacOS/MacAgency" --icon "$ICONSET"
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
rm -rf "$(dirname "$ICONSET")"

ROOT_KEY="    <key>MacAgencyRoot</key><string>$ROOT</string>"
[ -n "$BUNDLE" ] && ROOT_KEY=""
cat > "$APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>com.emuggie.macagency.menubar</string>
    <key>CFBundleName</key><string>MacAgency</string>
    <key>CFBundleDisplayName</key><string>MacAgency</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleExecutable</key><string>MacAgency</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$VERSION</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>LSUIElement</key><true/>
$ROOT_KEY
</dict>
</plist>
EOF

if [ -n "$BUNDLE" ]; then
    echo "built $APP (서명은 app/package.sh가 안의 파일을 다 넣은 뒤에 한다)"
    exit 0
fi
codesign --force --sign - "$APP"
echo "built $APP"

# 로그인 시 자동 실행이 설치돼 있으면 ~/Applications에 다시 복사하고 재시작한다
# (kickstart가 아니라 다시 등록해야 새 서명으로 뜬다)
if [ -f "$HOME/Library/LaunchAgents/com.emuggie.macagency.menubar.plist" ] && [ -z "${MACAGENCY_NO_RESTART:-}" ]; then
    /usr/bin/python3 "$ROOT/install.py" app restart
fi
