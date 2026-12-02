#!/bin/bash
# 내려받아 쓰는 앱을 만든다: dist/MacAgency.app, dist/MacAgency-<버전>.zip
#
#   MacAgency.app/Contents/MacOS/MacAgency             메뉴 막대 앱 (universal)
#   MacAgency.app/Contents/MacOS/macagency-hook        에이전트 훅 (Swift, universal)
#   MacAgency.app/Contents/Resources/runtime/          install.py, bin/, macagency/ (훅·엔진, /usr/bin/python3로 실행)
#   MacAgency.app/Contents/Resources/runtime/notifier/AgentNotifier.app   알림 앱 (universal)
#
# 처음 열면 앱이 ~/Applications로 자기를 복사하고 install.py bundle로 훅·자동 실행을 설치한다(core/Sources/MacAgencyApp/MacAgency.swift BundleSetup).
# ad-hoc 서명이라 받은 사람은 처음 한 번 시스템 설정 → 개인정보 보호 및 보안 → [그래도 열기]를 눌러야 한다.
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$(pwd)"
VERSION="$(/usr/bin/python3 -c 'import macagency; print(macagency.__version__)')"
DIST="$ROOT/dist"
APP="$DIST/MacAgency.app"
RUNTIME="$APP/Contents/Resources/runtime"

rm -rf "$DIST"
mkdir -p "$DIST"
MACAGENCY_OUT="$DIST" MACAGENCY_BUNDLE=1 MACAGENCY_UNIVERSAL=1 ./app/build.sh

# Swift 훅: 에이전트가 도구를 쓸 때마다 실행되므로 Python 대신 이것을 등록한다 (install.py SWIFT_HOOK)
MACAGENCY_UNIVERSAL=1 MACAGENCY_OUT="$APP/Contents/MacOS/macagency-hook" ./core/build.sh

mkdir -p "$RUNTIME/notifier"
cp install.py "$RUNTIME/"
ditto bin "$RUNTIME/bin"
ditto macagency "$RUNTIME/macagency"
find "$RUNTIME" -name __pycache__ -prune -exec rm -rf {} +
find "$RUNTIME" -name .DS_Store -delete
# 시스템 python3(3.9)용 바이트코드를 미리 넣어 둔다: 앱 안에는 실행 중에 쓰지 않는다(서명이 깨진다)
/usr/bin/python3 -m compileall -q "$RUNTIME/macagency" "$RUNTIME/install.py" >/dev/null

MACAGENCY_OUT="$RUNTIME/notifier" MACAGENCY_BUNDLE=1 MACAGENCY_UNIVERSAL=1 \
    MACAGENCY_ICON="$APP/Contents/Resources/AppIcon.icns" ./notifier/build.sh

# 안쪽(알림 앱)은 notifier/build.sh가 서명했다. 바깥 앱 서명이 runtime 파일 전체를 봉인한다
codesign --force --sign - "$APP"
codesign --verify --deep --strict "$APP"

ZIP="$DIST/MacAgency-$VERSION.zip"
ditto -c -k --keepParent "$APP" "$ZIP"
echo "packaged $ZIP ($(du -h "$ZIP" | cut -f1))"
