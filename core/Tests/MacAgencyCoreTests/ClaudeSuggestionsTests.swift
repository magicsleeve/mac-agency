import Foundation
import Testing
@testable import MacAgencyCore

@Suite struct ClaudeSuggestionsTests {
    static let setMode: JSON = ["type": "setMode", "mode": "acceptEdits", "destination": "session"]
    static let addDirectories: JSON = ["type": "addDirectories", "directories": ["/tmp/x"], "destination": "session"]

    func addRules(_ contents: [String], destination: String = "localSettings", behavior: String = "allow") -> JSON {
        ["type": "addRules", "rules": .array(contents.map { ["toolName": "Bash", "ruleContent": .string($0)] }),
         "behavior": .string(behavior), "destination": .string(destination)]
    }

    func payload(_ tool: String, _ suggestions: [JSON]) -> JSONObject {
        ["session_id": "s1", "cwd": "/tmp/demo", "tool_name": .string(tool),
         "tool_input": tool == "Bash" ? ["command": "ls"] : ["file_path": "/tmp/demo/a", "content": "x"],
         "permission_suggestions": .array(suggestions)]
    }

    func actions(_ payload: JSONObject) throws -> [String] {
        let wire = try #require(try ClaudeV2_1().toRequest("PermissionRequest", payload, Sandbox().ctx))
        return try ProtocolV1.decode(wire).actions
    }

    func updates(_ payload: JSONObject, _ outcome: String) -> JSON? {
        ClaudeV2_1().toOutput("PermissionRequest", payload, ["outcome": .string(outcome)], Sandbox().ctx)?["hookSpecificOutput"]?["decision"]?["updatedPermissions"]
    }

    @Test func prefixRulesForRiskyCommandsAreTooBroad() {
        for content in ["git push *", "git push:*", "git push*", "git *", "git:*", "git pus*", "git -C /x push *", "python3 *", "python3 -c *",
                        "/usr/bin/python3 *", "FOO=1 rm *", "rm:*", "rm*", "*", ":*", "", "cd /x && git push *"] {
            #expect(ClaudeSuggestions.isTooBroad(["toolName": "Bash", "ruleContent": .string(content)]), "\(content)")
        }
        #expect(ClaudeSuggestions.isTooBroad(["toolName": "Bash"]))
        for content in ["cargo test *", "npm run *", "git status:*", "git pull *", "rmx *", "git push origin main",
                        #"python3 -c "print('c d')""#, #"python3 -c "print(2\*3)""#] {
            #expect(!ClaudeSuggestions.isTooBroad(["toolName": "Bash", "ruleContent": .string(content)]), "\(content)")
        }
        #expect(!ClaudeSuggestions.isTooBroad(["toolName": "WebFetch", "ruleContent": "domain:example.com"]))
    }

    @Test func onlyAllowRulesAreSentBack() throws {
        let rule = addRules(["cargo test *", "npm run *"])
        let mixed = payload("Bash", [Self.addDirectories, rule, Self.setMode, addRules(["ls *"], behavior: "deny")])
        #expect(try actions(mixed) == ["allow", "always", "deny"])
        #expect(updates(mixed, "always") == [rule])
        #expect(updates(mixed, "allow") == nil)
        // 하나라도 위험하면 버튼이 없고, 응답이 와도 규칙을 보내지 않는다
        let risky = payload("Bash", [addRules(["cargo test *", "git push *"])])
        #expect(try actions(risky) == ["allow", "deny"])
        #expect(updates(risky, "always") == nil)
    }

    @Test func destinationIsNeverWidened() {
        #expect(updates(payload("Bash", [addRules(["ls *"], destination: "session")]), "always")?.array?.first?["destination"] == "session")
        #expect(updates(payload("Bash", [addRules(["ls *"], destination: "userSettings")]), "always")?.array?.first?["destination"] == "localSettings")
    }

    @Test func fileEditOffersAcceptEditsButton() throws {
        let write = payload("Write", [Self.addDirectories, Self.setMode])
        #expect(try actions(write) == ["allow", "accept_edits", "deny"])
        #expect(updates(write, "accept_edits") == [Self.setMode])
        #expect(updates(write, "always") == nil)
        let box = Sandbox(output: "accept_edits")
        #expect(Engine.ask(request(actions: ["allow", "accept_edits", "deny"]), box.ctx).outcome == "accept_edits")
        #expect(box.banners.first?.buttons == "edits")
        // mkdir 같은 Bash는 모드 변경만 제안되면 추가 버튼이 없다
        let mkdir = payload("Bash", [Self.addDirectories, Self.setMode])
        #expect(try actions(mkdir) == ["allow", "deny"])
        #expect(updates(mkdir, "accept_edits") == nil)
    }
}
