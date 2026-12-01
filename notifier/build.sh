#!/bin/bash
# macOS 알림 앱을 빌드하고 ad-hoc 서명한다.
set -euo pipefail
cd "$(dirname "$0")"

APP=AgentNotifier.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
swiftc -O main.swift -o "$APP/Contents/MacOS/AgentNotifier"

# 알림에 보이는 아이콘: 메뉴 막대 앱이 만든 로봇 아이콘을 쓴다 (app/build.sh를 먼저 실행)
ICON=../app/MacAgency.app/Contents/Resources/AppIcon.icns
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
# 알림 센터가 바뀐 아이콘을 다시 읽도록 등록을 갱신한다
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$APP" || true
echo "built $(pwd)/$APP"
