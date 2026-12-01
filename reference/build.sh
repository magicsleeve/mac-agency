#!/bin/bash
# main.swift를 ClaudeNotifier.app으로 빌드하고 ad-hoc 서명한다.
set -euo pipefail
cd "$(dirname "$0")"

APP=ClaudeNotifier.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
swiftc -O main.swift -o "$APP/Contents/MacOS/ClaudeNotifier"

cat > "$APP/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>com.emuggie.claudebar.notifier</string>
    <key>CFBundleName</key><string>ClaudeBar</string>
    <key>CFBundleDisplayName</key><string>ClaudeBar</string>
    <key>CFBundleExecutable</key><string>ClaudeNotifier</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>1.0</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>12.0</string>
    <key>LSUIElement</key><true/>
</dict>
</plist>
EOF

codesign --force --sign - "$APP"
echo "built $(pwd)/$APP"
