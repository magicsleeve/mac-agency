# 설계: 메뉴 막대 앱이 알림·대기열·사용량을 맡는다

상태: 초안 (2026-12-12). 구현 전 검토용.

## 1. 목표와 원칙

- **메뉴 막대 앱(MacAgency)이 꺼져 있으면 macAgency는 관여하지 않는다.** 훅은 바로 결정 없이 끝나고 에이전트 자체 프롬프트가 동작한다.
- 알림, 메뉴 카드, 사용량을 앱 한 곳에서 다룬다. 알림 앱(`AgentNotifier.app`)은 없앤다.
- 짧게 뜨는 프로세스(훅, 상태표시줄 명령)는 앱과 **직접 통신**하고 끝난다. 대기열 파일(`pending/`)과 사용량 파일 쓰기는 없앤다.
- 포커스·transcript 감시·시간 초과 판단은 지금처럼 훅(엔진)이 한다. 앱은 보여 주고 사용자 응답을 전달하는 역할만 한다.

## 2. 지금 구조와 문제

```
훅 ── Child.spawn ──▶ AgentNotifier.app (알림 1개, 결과 1줄 출력)
 └── pending/<id>.json ◀── 메뉴 막대 앱 (폴더 감시, 응답은 <id>.response 파일)
상태표시줄 명령 ── usage/claude.json (매번 읽고·고르고·씀)
```

- 알림마다 알림 앱 프로세스가 뜨고, 알림 권한이 AgentNotifier 이름으로 따로 잡힌다.
- 메뉴 막대 앱은 알림을 직접 거두지 못한다(파일 응답 → 훅 → 알림 앱 종료).
- 사용량: 상태표시줄이 다시 그릴 때마다 옛 값까지 파일에 쓰고, 여러 세션이 동시에 읽고 쓰며, 어느 세션 값이 최신인지 추측해야 한다.

## 3. 새 구조

```
macagency-hook ──┐                         ┌─▶ 알림 (UNUserNotificationCenter)
                 ├── 유닉스 소켓 ──▶ MacAgency ┼─▶ 메뉴 카드·대기열 (메모리)
statusline 명령 ─┘   <상태 폴더>/app.sock     └─▶ 사용량 (메모리 + 표시용 스냅숏 파일)
```

- 앱이 `<상태 폴더>/app.sock`(`~/Library/Application Support/macagency/app.sock`)에서 연결을 받는다.
- 메시지는 줄 단위 JSON이고 모든 메시지에 `"schema": 1`을 붙인다(엔진↔메뉴 막대 경계의 버전 번호를 대신한다).
- 연결이 안 되면 앱이 없는 것으로 본다. 생존 확인을 따로 하지 않는다.

### 3.1 요청 (훅 ↔ 앱)

요청 하나에 연결 하나. **연결이 살아 있는 동안이 요청의 수명이다.**

| 방향 | 메시지 | 내용 |
|---|---|---|
| 훅 → 앱 | `request` | 지금 `pending/<id>.json`의 내용(id, agent, session, kind, title, subtitle, body, detail, actions, target_bundle, created). 카드를 올린다 |
| 훅 → 앱 | `banner` | 지금 알림을 띄워라(유예·defer 구간이 끝난 시점). 남은 시간을 같이 보낸다 |
| 훅 → 앱 | `end` | 훅이 끝남(결과·이유 포함). 앱은 카드와 알림을 거둔다 |
| 앱 → 훅 | `response` | 사용자 응답: allow, always, deny, click, reply(+text), dismiss, typed |
| 훅 → 앱 | `watch-front` | 맨 앞 앱을 알려 달라(연결 직후, 포커스 확인 전에 보낸다) |
| 앱 → 훅 | `front` | 맨 앞 앱 번들 id(`bundle`). `watch-front`에 바로 한 번, 그 뒤 앱 전환(`didActivateApplicationNotification`)마다. 앱이 아직 모르면 `known: false` |

- 훅이 죽거나(SIGTERM, 시간 초과) 연결이 끊기면 앱은 카드와 알림을 거둔다. `end`가 없어도 같다.
- 앱이 죽거나 재시작하면 훅은 연결 끊김(EOF)을 보고 곧바로 결정 없이 끝난다(`cancelled`/`app`/`app-gone`). 앱이 없는 상태로 30분 기다리는 일이 없다.
- 기다리지 않는 알림(Copilot, `stop.reply` 끔)은 `notify` 한 번 보내고 연결을 닫는다. 앱이 알림을 10분 동안 보여 주고, 누르면 대상 앱을 연다.
- 다른 프로그램의 알림(`macagency-cli notify`)은 `message`(`title`, `message`, `from`, 선택 `activate`)를 보낸다. 앱별 방식·횟수 제한은 앱이 판단하고(`Hub.message`) `ok`(`shown`) 또는 `error`로 답한다.
- 훅은 기다리는 동안 맨 앞 앱을 `front` 메시지로 안다(`Engine.Link`). 예전엔 0.3초마다 `lsappinfo`를 두 번 띄웠다. `known: false`일 때만 `lsappinfo`로 묻는다.
- 키 입력으로 거두기(`keyboard.dismiss_on_typing`)는 앱이 감지하므로, 해당 요청 연결에 `response: typed`를 바로 보낸다(지금의 `Pending.typedIn` 파일 쓰기 대신).

### 3.2 엔진 변경 (`Engine.ask`)

1. 설정 확인 → 대상 앱 결정 → 포커스(skip) 판단: 지금과 같다.
2. 앱에 연결한다. **실패하면** `skipped`/`app`/`app-off`로 로그를 남기고 결정 없이 끝난다. `no-notifier` 오류는 없어진다.
3. `request` 전송 → 유예·defer 구간 → `banner`(배너를 켠 경우) → 대기 루프.
4. 대기 루프가 보는 것: 소켓의 `response`, 소켓 끊김, transcript 감시(`Watchers`), 터미널 복귀(`Return`), 시간 초과. 알림 앱 프로세스 대신 소켓을 본다.
5. 끝날 때 `end`를 보내고 닫는다. 로그 형식(`hook.log`)은 유지한다. `banner` 필드는 앱이 알림을 띄웠는지로 바꾼다.

### 3.3 알림 (앱)

- `notifier/main.swift`의 알림 코드를 앱으로 옮긴다: 버튼 묶음(none, yesno, always, reply), 답장 입력(`UNTextInputNotificationAction`), 눌렀을 때 대상 앱 활성화, 언어.
- 알림 id는 요청 id와 같게 해서, 앱이 카드에서 응답하거나 `end`를 받으면 알림을 바로 지운다.
- 알림 권한은 MacAgency 앱이 요청한다. 설치 창(`BundleSetup`)에서 [설치] 직후 요청하고, 거부했으면 설정 화면에 [시스템 설정 열기] 안내를 띄운다.

### 3.4 사용량 (Claude)

- 상태표시줄 명령은 `usage` 메시지(`agent`, `session`, `rate_limits`)를 보내고, **그 세션의 값**을 한 줄로 출력한다. 앱이 없거나 0.2초 안에 연결이 안 되면 보내지 않는다. 출력은 그대로 한다(상태표시줄을 막지 않는다).
- 앱은 세션별 마지막 값을 메모리에 둔다.
- `last_active_session`: Claude의 Stop 요청(`request`·`notify`)이 오거나, 설정 때문에 요청을 건너뛴 경우의 `activity` 메시지가 오면 그 세션으로 바꾼다. 응답을 받은 세션만 바뀐다.
- 메뉴 표시: `last_active_session`의 현재 값. 없으면 가장 최근에 받은 값. `resets_at`이 지난 값은 "초기화됨"으로 보여 준다.
- 앱 재시작 직후를 위해 표시한 값이 바뀔 때만 `usage/claude.json`에 스냅숏(값, `as_of`)을 쓰고, 시작할 때 읽는다.
- `Statusline.update`·`pick`·`merge`와 세션 맵 파일은 없앤다.
- 긴 작업 중 지연(Stop이 오기 전): 필요하면 나중에 Claude `PostToolUse`에서도 `activity`를 보낸다. 처음엔 넣지 않는다.

### 3.5 파일로 남는 것

세션 기록(`sessions/`), 고정(`pins.json`), 설정(`settings.json`), 설치 기록, 로그, 새 세션 실행 기록(`launches/`)은 앱이 꺼져 있어도 의미가 있는 지속 상태라 그대로 둔다.

## 4. 없애는 것

- `notifier/`(AgentNotifier 소스·빌드), 패키지의 `Contents/Helpers/AgentNotifier.app`
- `Notifier.swift`, 엔진↔알림 앱 프로토콜(`--protocol`), 버전 관리 표의 해당 줄
- 설치기의 알림 앱 `lsregister`, 점검(`doctor`)의 알림 앱 항목, 경고 `no-notifier`·`notifier_missing`
- `pending/` 대기열 파일과 `Pending.swift`의 파일 부분(`PendingRequest`, `writeResponse`, `load`), 앱의 `DirectoryWatcher`(pending 감시)
- 테스트의 가짜 알림 앱(`Sandbox.fakeNotifier`)

## 5. 테스트

- `Sandbox`가 임시 소켓에서 **가짜 앱 서버**(같은 프로세스의 스레드)를 띄운다. 받은 메시지를 기록하고, 정해 둔 시간 뒤 정해 둔 `response`를 보내거나 연결을 끊는다.
- 기존 엔진 테스트(메뉴 응답, transcript로 거둠, 포커스, 시간 초과, 설정)를 가짜 서버 기준으로 옮긴다. 새 테스트: 앱 없음 → `app-off`, 대기 중 앱 종료 → `app-gone`, 훅 종료 → 앱이 카드를 거둠.
- 소켓 경로는 104바이트 제한이 있어, 테스트는 짧은 임시 경로(`/tmp/...`)를 `MACAGENCY_SOCKET`으로 넘긴다.
- 앱 쪽 알림은 단위 테스트가 어렵다. 실제 설치 후 승인·거부·항상 허용·답장·✕·터미널 복귀를 Claude·Codex로 직접 확인한다.

## 6. 업데이트·호환

- 훅 명령은 앱 안의 `macagency-hook`을 가리키므로 앱과 함께 바뀐다. 업데이트 순간 이미 떠 있던 옛 훅은 옛 방식(알림 앱, pending 파일)으로 남는다. 옛 알림 앱이 새 패키지에 없으면 알림 없이 시간 초과·터미널 복귀로 끝난다. 이 정도는 받아들인다.
- 앱 재시작(업데이트 포함) 때 기다리던 요청은 모두 결정 없이 끝나고 에이전트 프롬프트로 넘어간다.
- 사용자 안내: 업데이트 후 알림 허용을 MacAgency로 다시 받는다. 시스템 설정의 AgentNotifier 항목은 남을 수 있다(지우는 방법은 확인 필요).
- 버전: 동작이 크게 바뀌므로 0.1.0. 릴리즈 노트에 "앱을 끄면 알림도 꺼진다"를 분명히 적는다.

## 7. 위험과 확인 필요

- **ad-hoc 서명 앱의 알림 권한:** 다시 빌드·설치할 때 유지되는지 확인 필요. AgentNotifier에서 문제가 없었으니 같을 것으로 보지만 앱 번들이 다르다.
- **LSUIElement 앱에서 알림 버튼·답장 입력:** 확인 필요. AgentNotifier도 `.accessory` 정책이라 될 것으로 본다.
- **앱 메인 스레드:** 소켓 처리는 백그라운드 큐에서 하고 화면 갱신만 메인으로 넘긴다. 앱이 멈추면 훅은 응답을 못 받지만 감시·시간 초과로 끝난다.
- **`macagency-cli menu-state`:** 대기열이 앱 메모리에 있으므로 앱에 `state`를 물어보게 바꾼다. 앱이 없으면 대기열 없이 보여 준다.
- **스크린샷 데모 데이터:** `pending/<id>.json`으로 만들던 데모를 `--snapshot`용 데모 입력 파일로 바꾼다.

## 8. 단계

1. 소켓 서버(앱)와 클라이언트(코어), 메시지 형식, 가짜 서버 테스트
2. 엔진을 소켓으로 전환, 앱에 알림 구현, 카드·응답 연결
3. 사용량을 `usage` 메시지로 전환
4. 알림 앱·pending 파일 제거, 설치기·점검·문서(README, AGENT.md, CLAUDE.md)·릴리즈 노트
5. 실제 설치 후 수동 확인 → 0.1.0 릴리즈

## 9. 결정 (2026-12-12)

1. 앱이 꺼져 있으면 완전히 관여하지 않는다 (Copilot 완료 알림 포함).
2. `macagency-cli menu-state`는 유지하고 앱에 `state`를 물어본다.
3. Claude `PostToolUse`의 `activity`를 처음부터 넣는다.
