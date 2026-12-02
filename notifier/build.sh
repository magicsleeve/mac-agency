#!/bin/bash
# macOS 알림 앱을 빌드하고 ad-hoc 서명한다.
# app/package.sh가 쓰는 환경변수: MACAGENCY_OUT(앱을 만들 폴더), MACAGENCY_ICON(icns), MACAGENCY_UNIVERSAL=1,
# MACAGENCY_BUNDLE=1(내려받는 앱 안에 넣을 때: Launch Services 등록은 설치할 때 한다)
set -euo pipefail
cd "$(dirname "$0")"

APP="${MACAGENCY_OUT:-$(pwd)}/AgentNotifier.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
if [ -n "${MACAGENCY_UNIVERSAL:-}" ]; then
    WORK="$(mktemp -d)"
    for ARCH in arm64 x86_64; do
        swiftc -O -target "$ARCH-apple-macos12.0" main.swift -o "$WORK/$ARCH"
    done
    lipo -create "$WORK/arm64" "$WORK/x86_64" -output "$APP/Contents/MacOS/AgentNotifier"
    rm -rf "$WORK"
else
    swiftc -O main.swift -o "$APP/Contents/MacOS/AgentNotifier"
fi

# 알림에 보이는 아이콘: 메뉴 막대 앱이 만든 로봇 아이콘을 쓴다 (app/build.sh를 먼저 실행)
ICON="${MACAGENCY_ICON:-../app/MacAgency.app/Contents/Resources/AppIcon.icns}"
if [ -f "$ICON" ]; then
    mkdir -p "$APP/Contents/Resources"
    cp "$ICON" "$APP/Contents/Resources/AppIcon.icns"
fi

cat > "$APP/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>com.emuggie.macagency.notifier</string>
    <key>CFBundleName</key><string>AgentNotifier</string>
    <key>CFBundleDisplayName</key><string>MacAgency</string>
    <key>CFBundleExecutable</key><string>AgentNotifier</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>1.0</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>12.0</string>
    <key>LSUIElement</key><true/>
</dict>
</plist>
EOF

codesign --force --sign - "$APP"
if [ -z "${MACAGENCY_BUNDLE:-}" ]; then
    # 알림 센터가 바뀐 아이콘을 다시 읽도록 등록을 갱신한다
    /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$APP" || true
fi
echo "built $APP"
