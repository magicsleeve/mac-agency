#!/bin/bash
# Swift 테스트. swift build(실행 파일)와 swift test(실행 파일 진입점 이름을 바꿔 빌드)를 번갈아 하면 증분 빌드가
# 실행 파일 링크에서 실패한다(_macagency_main 없음). 실행 파일의 목적 파일(.o)을 지우고 돌린다.
# 폴더째 지우면 빌드 계획에 남은 output-file-map.json이 사라져 다음 실행이 실패한다(파일이 여럿인 타깃).
set -euo pipefail
cd "$(dirname "$0")"
for target in macagency-cli macagency-hook MacAgencyApp; do
    rm -f .build/*/debug/"$target".build/*.o
done
swift test "$@"
