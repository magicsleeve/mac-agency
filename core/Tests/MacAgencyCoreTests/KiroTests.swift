import Foundation
import Testing
@testable import MacAgencyCore

/// Kiro CLI 3.8.1 실측 입력(2026-12-08, 경로·세션 ID만 바꿈)
@Suite struct KiroTests {
    let kiro = KiroV3()
    let permission: JSONObject = [
        "session_id": "sess_demo", "hook_event_name": "PermissionRequest", "cwd": "/tmp/demo", "tool_name": "execute_bash",
        "tool_input": ["command": "mkdir -p probe && echo hi > probe/a.txt && rm -rf probe",
                       "description": "Create, write, and remove probe directory"],
        "permission": ["capability": "shell", "resource": "mkdir -p probe && echo hi > probe/a.txt && rm -rf probe",
                       "command": "mkdir -p probe && echo hi > probe/a.txt && rm -rf probe"],
    ]

    @Test func permissionRequestIsHandedOffToKiroPrompt() throws {
        let ctx = Sandbox().ctx
        let wire = try #require(try kiro.toRequest("PermissionRequest", permission, ctx))
        let request = try ProtocolV1.decode(wire)
        #expect(request.kind == "permission" && request.agent == "kiro" && request.session == "sess_demo")
        #expect(request.title == "Kiro · demo")
        #expect(request.subtitle == "Create, write, and remove probe directory")
        #expect(request.body == "$ mkdir -p probe && echo hi > probe/a.txt && rm -rf probe")
        #expect(request.actions == ["allow", "deny"])
        // Kiro 프롬프트는 훅이 끝나야 뜬다: 보고 있으면 바로 넘기고, 돌아오면 거두고, 넘길 땐 카드로 알린다
        #expect(request.focus == "skip" && request.cancelOnFocus && request.handoff && request.wait)
        #expect(request.log["capability"] == "shell")
    }

    @Test func permissionDecisionUsesHookSpecificOutput() {
        let ctx = Sandbox().ctx
        func output(_ outcome: String) -> JSON? {
            kiro.toOutput("PermissionRequest", permission, ["protocol": 1, "outcome": .string(outcome), "text": "",
                                                            "source": "notification", "reason": ""], ctx)
        }
        #expect(output("allow") == ["hookSpecificOutput": ["decision": ["behavior": "allow"]]])
        #expect(output("deny")?["hookSpecificOutput"]?["decision"]?["behavior"] == "deny")
        #expect(output("deny")?["hookSpecificOutput"]?["decision"]?["message"]?.string?.isEmpty == false)
        for outcome in ["click", "dismissed", "timeout", "cancelled", "skipped"] { #expect(output(outcome) == nil) }  // Kiro 프롬프트로
    }

    @Test func stopOnlyNotifies() throws {
        let ctx = Sandbox().ctx
        let stop: JSONObject = ["session_id": "sess_demo", "hook_event_name": "Stop", "cwd": "/tmp/demo", "running_jobs": []]
        let request = try ProtocolV1.decode(try #require(try kiro.toRequest("Stop", stop, ctx)))
        #expect(request.kind == "stop" && !request.wait && request.actions.isEmpty)
        #expect(kiro.toOutput("Stop", stop, ["outcome": "reply", "text": "next"], ctx) == nil)
    }

    @Test func statusEvents() {
        #expect(kiro.toStatus("SessionStart", ["session_id": "s", "cwd": "/tmp/demo"])! == ("s", "started"))
        #expect(kiro.toStatus("UserPromptSubmit", ["session_id": "s", "prompt": "hi"])! == ("s", "working"))
        #expect(kiro.toStatus("PostToolUse", ["session_id": "s", "tool_name": "execute_bash"])! == ("s", "working"))
        #expect(kiro.toStatus("SessionEnd", ["session_id": "s", "reason": "shutdown"])! == ("s", "ended"))
        #expect(kiro.toStatus("Stop", [:]) == nil)
        #expect(Hooks.resolve("kiro", "kiro-cli 3.8.1")?.name == "kiro/v3")
        #expect(Hooks.resolve("kiro", "kiro-cli 3.3.0") == nil)  // PermissionRequest는 3.4부터
    }

    @Test func installerWritesOwnHookFileAndRemovesIt() throws {
        let t = InstallBox(versions: ["kiro": "kiro-cli 3.8.1"])
        let first = try t.installer.installAgent("kiro", dryRun: false, replaceClaudebar: false)
        #expect(first["status"]?.string == "written" && first["hook"]?.string == "kiro/v3")
        let data = t.read(".kiro/hooks/macagency.json")
        #expect(data["version"] == "v1")
        let hooks = data["hooks"]?.array ?? []
        #expect(hooks.compactMap { $0["trigger"]?.string } == ["PermissionRequest", "Stop", "SessionStart", "UserPromptSubmit",
                                                               "PostToolUse", "SessionEnd"])
        let permission = try #require(hooks.first)
        #expect(permission["name"] == "macagency-PermissionRequest" && permission["matcher"] == "*" && permission["timeout"] == 1800)
        #expect(permission["action"]?["type"] == "command")
        #expect(permission["action"]?["command"]?.string?.hasSuffix("macagency-hook --hook kiro/v3 --event PermissionRequest") == true)
        #expect(try t.installer.installAgent("kiro", dryRun: false, replaceClaudebar: false)["status"]?.string == "unchanged")
        #expect(Installer.installedCommands(data, "kiro").count == hooks.count)
        #expect(!t.installer.doctor().contains { $0.subject == "kiro" && $0.level == "error" })
        // MCP: kiro-cli mcp add --name macagency --scope global --command <cli> --args [...]
        #expect(t.calls.contains { $0.count > 3 && Array($0[1...3]) == ["mcp", "add", "--name"] && $0.last == #"["mcp", "--agent", "kiro"]"# })

        // 다른 사람이 같은 파일에 넣은 훅은 남긴다
        var mixed = data
        mixed["hooks"] = .array(hooks + [["name": "other", "trigger": "Stop", "action": ["type": "command", "command": "echo hi"]]])
        t.write(".kiro/hooks/macagency.json", .object(mixed))
        _ = try t.installer.uninstallAgent("kiro", dryRun: false)
        #expect(t.read(".kiro/hooks/macagency.json")["hooks"]?.array?.count == 1)
        // 우리 것만 남았으면 파일을 지운다
        _ = try t.installer.installAgent("kiro", dryRun: false, replaceClaudebar: false)
        t.write(".kiro/hooks/macagency.json", .object(data))
        _ = try t.installer.uninstallAgent("kiro", dryRun: false)
        #expect(!Files.exists(t.home + "/.kiro/hooks/macagency.json"))
    }
}
