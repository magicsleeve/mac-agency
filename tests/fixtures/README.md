# 훅 입력 샘플

`<agent>/<변환기>/<이벤트>.json`. 변환기 하나가 다루는 에이전트 버전의 훅 입력 예시다.

- claude/v2_1: claudebar에서 실사용한 형식 기준
- copilot: 1.0.117 실제 입력(capture, 2026-12-01). 경로만 /tmp로 바꿨다.
- codex, antigravity: 문서·도움말을 보고 만든 샘플. 설치 후 실제 입력으로 교체한다.
  `~/Library/Application Support/macagency/capture` 파일을 만들어 두면 훅이 실제 입력을
  `captures/<변환기>/`에 저장한다.
