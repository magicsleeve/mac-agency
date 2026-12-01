#!/bin/bash
# MacAgency.swift를 MacAgency.app(메뉴 막대 앱)으로 빌드하고 ad-hoc 서명한다.
# 앱은 이 저장소의 bin/macagency를 실행하므로 저장소 경로를 Info.plist(MacAgencyRoot)에 넣는다.
set -euo pipefail
cd "$(dirname "$0")"
ROOT="$(cd .. && pwd)"

APP=MacAgency.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
swiftc -O -parse-as-library MacAgency.swift -o "$APP/Contents/MacOS/MacAgency"

# 앱 아이콘: 빌드한 앱이 종 모양을 그려 주면 icns로 묶는다
ICONSET="$(mktemp -d)/AppIcon.iconset"
mkdir -p "$APP/Contents/Resources"
"$APP/Contents/MacOS/MacAgency" --icon "$ICONSET"
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
rm -rf "$(dirname "$ICONSET")"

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
    <key>CFBundleShortVersionString</key><string>2.0.0</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>LSUIElement</key><true/>
    <key>MacAgencyRoot</key><string>$ROOT</string>
</dict>
</plist>
EOF

codesign --force --sign - "$APP"
echo "built $(pwd)/$APP"

# 로그인 시 자동 실행이 설치돼 있으면 ~/Applications에 다시 복사하고 재시작한다
# (kickstart가 아니라 다시 등록해야 새 서명으로 뜬다)
if [ -f "$HOME/Library/LaunchAgents/com.emuggie.macagency.menubar.plist" ] && [ -z "${MACAGENCY_NO_RESTART:-}" ]; then
    /usr/bin/python3 "$ROOT/install.py" app restart
fi
