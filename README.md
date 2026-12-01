# macAgency

macOS에서 코딩 에이전트(Claude Code, Codex CLI, GitHub Copilot CLI, Antigravity CLI)가 **승인을 기다리거나 작업을 마치면**
알림을 띄우고, 알림이나 메뉴 막대에서 바로 승인·거부·답장할 수 있게 한다. 표준 라이브러리만 쓴다(macOS `/usr/bin/python3` 3.9).

## 구조

```
에이전트 훅 ──stdin JSON──▶ bin/macagency-hook --hook codex/v0_172 --event Stop
                              │
            macagency/hooks/<agent>/<버전>.py   에이전트 입력 ↔ macAgency 프로토콜 변환만 한다
                              │  {"protocol": 1, "kind": ..., "actions": [...], ...}
            macagency/client.py → protocol/v1.py (decode) → engine.py
                              │  대기열 등록 · 포커스 감지 · 알림 · 응답 대기 · 로그 (에이전트를 모름)
                              ├─▶ notifier/AgentNotifier.app  (알림 1개, 결과 1줄 출력)
                              └─▶ pending/<id>.json  ◀── app/MacAgency.app (메뉴 막대) ── bin/macagency-respond

app/MacAgency.app ── bin/macagency menu-state ──▶ 화면 상태 JSON (대기열 · 사용량 · 경고)
```

| 경로 | 역할 |
|---|---|
| `macagency/hooks/<agent>/v*.py` | 에이전트·버전 범위별 훅 변환기 |
| `macagency/protocol/v*.py` | macAgency 공통 요청/결과 형식(버전별 codec) |
| `macagency/engine.py` | 에이전트 무관 처리 |
| `macagency/pending.py` | 훅 ↔ 메뉴 막대 대기열 (`~/Library/Application Support/macagency/pending/`) |
| `macagency/watchers.py` | 알림 중 "다른 곳에서 이미 응답했는지" 감시 (Claude transcript) |
| `macagency/health.py` | 메뉴 막대용 빠른 점검 (업데이트·오류 감지) |
| `macagency/usage.py` | 사용량: 에이전트가 남긴 로컬 파일만 읽음 |
| `macagency/menu.py` | 메뉴 막대 앱이 그릴 화면 상태(schema 1) |
| `app/` | SwiftUI 메뉴 막대 앱 소스와 빌드 스크립트 |
| `bin/macagency-statusline` | Claude Code 상태표시줄 명령: 사용률을 파일로 저장 |
| `notifier/` | Swift 알림 앱 소스와 빌드 스크립트 |
| `bin/macagency` | `ask`(프로토콜 요청 직접 처리), `version` |
| `install.py` | 설치·제거·점검 |

로그: `~/Library/Logs/macagency/hook.log` (JSON lines). 설치 기록: `~/Library/Application Support/macagency/installed.json`.

## 버전 관리

형식이 바뀔 수 있는 경계마다 버전 번호를 둔다. 실행 중에는 버전을 확인하지 않고(느려지지 않게), 설치할 때 고정하고 점검 때 비교한다.

| 경계 | 버전 표시 | 바뀌면 |
|---|---|---|
| 에이전트 훅 입출력 | 변환기 모듈 `MIN_VERSION`~`MAX_VERSION`, `VERIFIED` | 새 변환기 모듈 추가 |
| 변환기 ↔ 엔진 | 요청의 `"protocol": N`, 결과도 같은 N으로 | `protocol/v{N+1}.py` 추가, 이전 codec은 쓰는 변환기가 남아 있는 동안 유지 |
| 엔진 ↔ 알림 앱 | `--protocol N` (모르면 앱이 `unsupported-protocol` 출력) | 알림 앱과 `notifier.py` 함께 갱신 |
| 엔진 ↔ 메뉴 막대 | 대기·응답 파일의 `"schema": N` | 모르는 schema 항목은 메뉴에서 응답 불가로 표시 |
| Python ↔ 메뉴 막대 앱 | `menu-state`의 `"schema": N` | 앱이 모르는 schema면 "앱 다시 빌드" 안내 |
| 설치 기록 | `installed.json`의 `"schema"` | 읽지 못하면 재설치 안내 |

- **설치 시:** `<cmd> --version`으로 버전을 읽어 그 범위를 다루는 변환기를 골라 훅 명령에 고정한다. 맞는 변환기가 없으면 설치를 거부한다.
- **업데이트 감지:** 설치 때 실행 파일 지문(실제 경로·크기·수정 시각)을 기록하고, 메뉴 막대가 stat만으로 비교해 "업데이트됨"을 띄운다.
- **형식 이상:** 변환기가 입력을 이해하지 못하면 결정 없이 끝내고(에이전트 자체 프롬프트가 동작) `unrecognized-payload`와 받은 키 목록을 로그에 남긴다. 메뉴 막대가 이를 경고로 보여준다.
- **실제 입력 수집:** `~/Library/Application Support/macagency/capture` 파일을 만들어 두면 훅 입력을 `captures/<변환기>/`에 저장한다. 테스트 샘플(`tests/fixtures/`)을 실제 입력으로 바꿀 때 쓴다.
  명령·메시지 원문이 들어 있으므로 이벤트별 최근 20개만 남기고, 다 모았으면 `capture` 파일을 지운다.
- **요청 설명:** Bash는 에이전트가 보낸 설명(Claude·Copilot `description`, Codex `justification`)을 부제로 쓴다.
  Claude의 다른 도구는 이번 턴에서 도구 호출 직전에 Claude가 쓴 문장을 본문 첫 줄에 붙인다.
  완료 알림은 마지막 메시지의 첫 줄(마크다운·코드·표 제외, 길면 첫 문장)을 본문 첫 줄로 둔다.

### 새 에이전트 버전이 나왔을 때

1. `install.py doctor`가 "범위 밖" 또는 "확인 권장"을 알려준다.
2. 형식이 같으면: 변환기의 `MAX_VERSION`·`VERIFIED`를 갱신한다.
3. 형식이 바뀌었으면: 기존 모듈의 `MAX_VERSION`을 닫고 `hooks/<agent>/v<새버전>.py`를 만들어 `hooks/__init__.py`의 `REGISTRY`에 등록하고, `tests/fixtures/<agent>/<새모듈>/`에 실제 입력 샘플을 넣는다.
4. `install.py install --agent <agent>`로 다시 설치한다.

## 지원 현황

| 에이전트 | 변환기 (확인 버전) | 권한 요청 알림 | 알림·메뉴에서 승인 | 완료 알림 | 답장으로 이어가기 | 다른 곳에서 응답 감지 |
|---|---|---|---|---|---|---|
| Claude Code | `claude/v2_1` (2.1.333) | ✅ | ✅ 항상 허용 포함 | ✅ | ✅ `decision:block` | ✅ transcript |
| Codex CLI | `codex/v0_172` (0.172.0) | ✅ | ✅ | ✅ | ✅ `decision:block` | 앱으로 돌아오면 거둠 |
| Copilot CLI | `copilot/v1_0` (1.0.117) | ✅ 알림만 | ❌ 응답 형식 미문서화 | ✅ 알림만 | ❌ | - |
| Antigravity CLI | `antigravity/v1_5` (1.5.18) | 등록 안 함* | - | ✅ | ✅ `decision:continue` | 앱으로 돌아오면 거둠 |

\* Antigravity의 `PreToolUse`는 권한이 필요 없는 호출에도 매번 실행돼, 등록하면 파일 읽기마다 알림이 뜨고 에이전트가 멈춘다. 변환기는 처리할 수 있지만 설치기는 등록하지 않는다.

에이전트별 동작:
- **Claude:** 터미널 프롬프트가 훅과 동시에 뜬다(claudebar에서 확인). 그래서 터미널을 보고 있는 동안엔 알림 없이 메뉴 막대 대기열에만 올리고, 다른 앱으로 가면 알림을 띄운다. 어디서 응답하든 transcript로 알아채 알림을 거둔다.
- **Codex:** 승인 프롬프트가 훅과 동시에 뜨는지 확인되지 않아, 터미널을 보고 있으면 알림을 띄우지 않고 바로 넘긴다.
- **Copilot:** 결정 응답 형식이 없어 알림만 띄우고 기다리지 않는다(에이전트를 막지 않음).

### 미확인 사항
- Codex·Copilot·Antigravity의 훅 입력 샘플은 문서·도움말 기준이다. 실제 입력으로 검증하지 않았다.
- Antigravity CLI가 문서의 전역 경로 `~/.gemini/config/hooks.json`을 실제로 읽는지.
- 형식 근거는 각 변환기 모듈의 `SOURCES`에 적었다.

## 메뉴 막대 앱

SwiftUI 앱(`app/MacAgency.swift`). 화면만 그리고, 판단은 `bin/macagency menu-state`(Python)가 한다.

- 아이콘: 대기 건이 있으면 🔔 + 건수, 경고가 있으면 ⚠, 아니면 🔔.
- 에이전트별 구역: 이름 옆에 세션마다 버튼 하나(승인 대기 `?` 주황, 답장 대기 `!` 파랑), 아래에 사용량 막대와 초기화까지 남은 시간.
- 그 아래에 요청 카드 하나만 보인다(기본: 가장 오래된 승인 대기). `?`/`!`를 누르면 카드가 그 세션의 요청으로 바뀐다.
  에이전트는 승인을 한 번에 하나씩 받으므로 같은 세션의 요청 여러 건은 아이콘 하나로 묶고, 맨 앞 것(승인 대기 먼저, 오래된 순)만 보여준다.
  카드에 "이 세션 대기 N건"을 표시하고, 처리하면 다음 건이 올라온다.
- 카드의 📌를 누르면 그 세션을 고정한다(`<상태 폴더>/pins.json`, `bin/macagency pin add|remove`). 고정한 세션은 대기 요청이
  없어도 아이콘이 남는다: 승인 대기 `?`, 답장(다음 지시) 대기 `!`, 진행 중 `–`. 요청이 끝나도 세션이 계속 기다리면
  상태를 유지한다(예: 완료 알림을 답장 없이 닫으면 `!` 유지). Claude는 transcript에 새 메시지가 기록되면 `–`로 바뀐다
  (`macagency/sessions.py`). Codex·Antigravity는 다음 요청이 올 때까지 마지막 상태를 유지한다. 고정한 아이콘이 맨 앞에 오고 작은 핀이 붙는다.
  `–`를 누르면 [창으로 이동]·고정 해제 카드.
- 고정한 세션이 `!`인데 답장 창(훅)이 이미 닫혔으면, 카드의 입력칸으로 보낸 지시를 그 세션의 터미널에 직접 입력한다
  (`macagency/send.py`). herdr는 `hc send --if idle`, Terminal.app·iTerm2는 훅 때 기록한 tty와 같은 탭을 찾아 입력한다
  (처음 한 번 자동화 권한을 묻는다. 줄바꿈은 공백으로 바꿔 한 줄로 보낸다). 주소를 모르거나 다른 터미널이면 입력칸 대신 안내만 보인다.
  카드: 제목, 요청 내용(누르면 전체), [취소]·[승인]. 작업 완료 건은 답장 입력칸.
  [취소]는 거부로 전달된다. 버튼이 없는 요청(질문·플랜 승인 등)은 [창으로 이동].
  작업 완료 카드의 ✕는 답장 없이 닫는다(에이전트는 그대로 멈추고 알림도 사라진다).
- 에이전트 줄 맨 오른쪽 **+**(Claude·Codex·Copilot): 최근 폴더나 다른 폴더를 고르면 설정의 터미널 명령으로 새 터미널을 열어
  에이전트를 실행하고, 시작되는 동안 `…`를 띄운다. 세션 시작 훅(`SessionStart`/`sessionStart`)이 실행 기록과 연결해
  그 세션을 고정하고 `!`(첫 지시 대기)로 둔다(`macagency/launch.py`). Antigravity는 세션 시작 훅이 없어 + 버튼이 없다.
  터미널 명령 기본값 `open -a Terminal {script}`. 자리표시자 `{script}` `{folder}` `{agent}` `{command}` `{launch}`.
- 앱 종료는 ⚙ 설정 맨 아래 [MacAgency 종료]. 꺼도 알림·승인은 동작한다. 다시 켜려면 Spotlight·Launchpad·Finder의
  응용 프로그램(`~/Applications/MacAgency.app`)에서 MacAgency를 연다. 로그인하면 자동으로 켜진다.
- 대기열 폴더가 바뀌면 즉시, 메뉴가 열려 있는 동안엔 30초마다 갱신. 닫혀 있을 땐 아무것도 실행하지 않는다.
- 상단 ⚙: 설정 화면. 바꾸면 다음 요청부터 적용된다(`<상태 폴더>/settings.json`, `bin/macagency settings get|set|reset`).

  | 설정 | 기본값 | 내용 |
  |---|---|---|
  | 언어 | 시스템 설정 | 한국어 · English |
  | 창 너비 | 좁게(380pt) | 좁게 · 보통(460) · 넓게(560). 바로 적용 |
  | 최대 높이 | 620pt | 480 · 620 · 800 · 1000. 내용이 적으면 그보다 작다. 바로 적용 |
  | 승인 요청 · 응답 기다리는 시간 | 30분 | 5·10·15·30분. 지나면 에이전트 자체 프롬프트로 넘어간다 |
  | 승인 요청 · 알림 배너 | 켬 | 끄면 메뉴 대기열에만 올린다 |
  | 작업 완료 · 응답 기다리는 시간 | 30분 | 위와 같음 |
  | 작업 완료 · 알림 배너 | 켬 | 위와 같음 |
  | 작업 완료 · 터미널로 돌아가면 거두기 | 켬 | 끄면 답장하거나 시간이 지날 때까지 남는다 |
  | 작업 완료 · 터미널을 보고 있을 때도 메뉴에 올리기 | 끔 | 켜면 보고 있는 동안엔 메뉴에만, 다른 앱으로 가면 알림 |
  | 에이전트별 켜기 | 켬 | 끄면 macAgency가 관여하지 않는다 |

  시간은 훅 timeout(약 31분)을 넘길 수 없어 30분이 최대다. 승인 요청의 "터미널을 보고 있을 때" 동작은 에이전트마다 맞는 값이 달라(Claude는 터미널 프롬프트와 동시에 뜸) 설정으로 열지 않았다.
- 언어: 한국어·영어. 설정의 "언어"(시스템 설정 | 한국어 | English)를 따르고, 시스템 설정이면 macOS 선호 언어 중 처음 나오는 한국어/영어(없으면 영어).
  메뉴·알림 문구·알림 버튼·사용량 이름·경고가 바뀐다. 문구는 `macagency/i18n.py`(Python)와 Swift의 `L(ko, en)`에 있다.
  에이전트가 보낸 내용(명령·메시지), 로그, `install.py` 출력은 번역하지 않는다. 이미 대기 중인 요청은 만들어질 때의 언어로 남는다.
- 화면 확인: `app/MacAgency.app/Contents/MacOS/MacAgency --snapshot out.png [--settings]` (`MACAGENCY_LANG=en`이면 영어)

## 사용량 (키체인·네트워크 없음)

| 에이전트 | 출처 | 표시 |
|---|---|---|
| Claude | Claude Code 상태표시줄 입력의 `rate_limits` → `bin/macagency-statusline`이 `usage/claude.json`에 저장 | 세션(5시간)·주간 %와 초기화 시각 |
| Codex | `~/.codex/sessions/**/rollout-*.jsonl`의 마지막 `rate_limits` | 창별 %와 초기화 시각 |
| Copilot | `~/.copilot/session-state/*/events.jsonl`의 프리미엄 요청 누적 | 이번 달(UTC) 사용 횟수만. 한도는 로컬에 없음 |
| Antigravity | 없음 | 표시 불가 (사용량은 키체인 토큰으로 API를 불러야만 얻을 수 있음) |

값은 해당 에이전트를 마지막으로 쓴 시점 기준이고, 10분 넘게 지난 값엔 "N분 전 기준"을 붙인다.

## 설치

```sh
./app/build.sh                               # 메뉴 막대 앱 빌드 (앱 아이콘도 만든다)
./notifier/build.sh                          # 알림 앱 빌드 (ad-hoc 서명, 앱 아이콘을 가져다 쓴다)
/usr/bin/python3 -m unittest                 # 테스트
python3 install.py install --dry-run         # 바뀔 내용 미리보기
python3 install.py install [--agent codex]   # 설치 (원본은 <파일>.<시각>.bak)
python3 install.py app install               # 메뉴 막대 앱을 ~/Applications에 복사 + 로그인 시 자동 실행 + 지금 실행
python3 install.py app restart               # 다시 복사하고 재시작 (app/build.sh가 빌드 후 자동으로 부른다)
python3 install.py statusline install        # Claude 사용량 기록 (다른 상태표시줄이 있으면 거부)
python3 install.py doctor                    # 점검
python3 install.py uninstall [--agent codex]
```

- Claude에는 claudebar 훅이 이미 있으면 알림이 두 번 뜨므로 설치를 거부한다. `--replace-claudebar`로 교체한다.
- 처음 알림이 뜰 때 AgentNotifier 알림 권한을 허용하고, 시스템 설정 → 알림에서 스타일을 "알림"으로 바꿔야 5초 뒤 사라지지 않는다.
- 이 앱은 키체인에 접근하지 않는다.
- 메뉴 막대 앱을 `launchctl kickstart -k`로 재시작하지 않는다. launchd가 등록 때의 ad-hoc 서명을 기억해, 다시 빌드한 앱은
  첫 실행이 Launch Constraint Violation으로 막힌다. `install.py app restart`(bootout → bootstrap)를 쓴다.
