#!/bin/bash
# Swift 테스트. swift build(실행 파일)와 swift test(실행 파일 진입점 이름을 바꿔 빌드)를 번갈아 하면 증분 빌드가
# 실행 파일 링크에서 실패한다(_macagency_main 없음). 실행 파일 중간 결과를 지우고 돌린다.
set -euo pipefail
cd "$(dirname "$0")"
for target in macagency-cli macagency-hook MacAgencyApp; do
    rm -rf .build/*/debug/"$target".build
done
swift test "$@"
