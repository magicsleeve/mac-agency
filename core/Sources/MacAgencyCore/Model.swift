import Foundation

/// 내부 표현. 훅 변환기와 엔진 사이의 wire 형식(Protocol.swift)과 분리돼 있다.
public let kinds = ["permission", "stop"]
public let allActions = ["allow", "always", "accept_edits", "deny", "reply"]
public let focusPolicies = ["defer", "skip"]
public let outcomes = ["allow", "always", "accept_edits", "deny", "reply", "click", "dismissed", "timeout", "cancelled", "skipped", "error"]

/// wire 요청이 지원하는 프로토콜 형식이 아니다
public struct ProtocolError: Error, CustomStringConvertible {
    public let description: String
    public init(_ description: String) { self.description = description }
}

/// 에이전트 훅 입력이 변환기가 아는 형식이 아니다 (에이전트 업데이트로 형식이 바뀌었을 수 있음)
public struct PayloadError: Error, CustomStringConvertible {
    public let description: String
    public init(_ description: String) { self.description = description }
}

/// 알림을 띄운 동안 '다른 곳에서 이미 응답했는지' 감시하는 방법
public struct Watch {
    public var type: String
    public var params: JSONObject
}

public struct Request {
    public var kind: String
    public var agent: String
    public var title: String
    public var body: String
    public var subtitle = ""
    /// 메뉴 카드를 펼쳤을 때 보여 줄 전체 내용 (body는 요약). 알림에는 쓰지 않는다
    public var detail = ""
    public var cwd = ""
    public var session = ""
    public var actions: [String] = []
    /// defer: 대상 앱을 보고 있으면 알림 없이 대기열에만 올려두고 기다린다 / skip: 보고 있으면 바로 끝낸다
    public var focus = "skip"
    /// 알림이 뜬 뒤 사용자가 대상 앱으로 돌아오면 알림을 거두고 끝낸다
    public var cancelOnFocus = true
    /// 사용자가 대상 앱(터미널)에 있어서 훅을 끝내면, 요청은 에이전트 자체 프롬프트로 넘어간다.
    /// 메뉴에는 입력을 막은 카드로 남겨 "터미널에서 답하세요"를 보여 준다 (Claude 서브에이전트)
    public var handoff = false
    /// 에이전트가 자기 앱(예: Claude 데스크톱 앱) 안에서 돌아 그 앱이 같은 요청을 직접 알린다.
    /// 설정(permission.banner_in_agent_app)을 켜지 않았으면 배너 없이 메뉴 막대 대기열에만 올린다
    public var appNotifies = false
    /// false: 알림만 띄우고 기다리지 않는다 (응답을 돌려줄 수 없는 에이전트)
    public var wait = true
    /// 알림을 띄우기 전 유예 시간(초). 자동 승인 분류기 등이 먼저 처리할 기회를 준다
    public var grace = 0.0
    public var timeout = 1800.0
    /// false: 알림 배너 없이 메뉴 막대 대기열에만 올린다 (사용자 설정. wire 프로토콜에는 없다)
    public var banner = true
    /// 대상 앱이 이 시간(초) 동안 계속 맨 앞에 있어야 '돌아왔다'고 본다 (사용자 설정)
    public var focusDelay = 0.0
    public var watch: Watch?
    public var targetBundle: String?
    /// 에이전트를 띄운 앱 (엔진이 채운다. wire 프로토콜에는 없다)
    public var origin: AppOrigin?
    public var log = JSONObject()

    public init(kind: String, agent: String, title: String, body: String) {
        self.kind = kind
        self.agent = agent
        self.title = title
        self.body = body
    }
}

public struct HookResult: Equatable {
    public var outcome: String
    public var text = ""
    /// notification | menu | watch | focus | keyboard | app | engine
    public var source = ""
    public var reason = ""

    public init(_ outcome: String, text: String = "", source: String = "", reason: String = "") {
        self.outcome = outcome
        self.text = text
        self.source = source
        self.reason = reason
    }
}
