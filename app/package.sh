#!/bin/bash
# 내려받아 쓰는 앱을 만든다: dist/MacAgency.app, dist/MacAgency-<버전>.zip (Apple Silicon·Intel 공용, ad-hoc 서명)
#
#   MacAgency.app/Contents/MacOS/MacAgency                 메뉴 막대 앱
#   MacAgency.app/Contents/MacOS/macagency-hook            에이전트 훅
#   MacAgency.app/Contents/MacOS/macagency-cli             설치기·MCP 서버·상태표시줄 명령
#   MacAgency.app/Contents/Helpers/AgentNotifier.app       알림 앱
#
# 처음 열면 앱이 ~/Applications로 자기를 복사하고 훅·자동 실행을 설치한다 (Installer.setup, 명령으로는 macagency-cli setup).
# ad-hoc 서명이라 받은 사람은 처음 한 번 시스템 설정 → 개인정보 보호 및 보안 → [그래도 열기]를 눌러야 한다.
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$(pwd)"
VERSION="$(sed -n 's/.*static let version = "\([^"]*\)".*/\1/p' core/Sources/MacAgencyCore/Pending.swift)"
DIST="$ROOT/dist"
APP="$DIST/MacAgency.app"

rm -rf "$DIST"
mkdir -p "$DIST"
MACAGENCY_OUT="$DIST" MACAGENCY_BUNDLE=1 MACAGENCY_UNIVERSAL=1 ./app/build.sh
for PRODUCT in macagency-hook macagency-cli; do
    MACAGENCY_PRODUCT="$PRODUCT" MACAGENCY_UNIVERSAL=1 MACAGENCY_OUT="$APP/Contents/MacOS/$PRODUCT" ./core/build.sh
done
mkdir -p "$APP/Contents/Helpers"
MACAGENCY_OUT="$APP/Contents/Helpers" MACAGENCY_BUNDLE=1 MACAGENCY_UNIVERSAL=1 \
    MACAGENCY_ICON="$APP/Contents/Resources/AppIcon.icns" ./notifier/build.sh

# 안쪽(실행 파일·알림 앱)은 각자 서명했다. 바깥 앱 서명이 전체를 봉인한다
codesign --force --sign - "$APP"
codesign --verify --deep --strict "$APP"

ZIP="$DIST/MacAgency-$VERSION.zip"
ditto -c -k --keepParent "$APP" "$ZIP"
echo "packaged $ZIP ($(du -h "$ZIP" | cut -f1))"
