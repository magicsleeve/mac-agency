import Foundation
import Testing
@testable import MacAgencyCore

/// 가짜 에이전트(버전만 출력)와 기록하는 실행기로 설치기를 시험한다
final class InstallBox {
    let box = Sandbox()
    var calls: [[String]] = []
    var mcpOutput = ""
    lazy var installer: Installer = Installer(ctx: box.ctx, app: box.base + "/user/Applications/MacAgency.app") { [unowned self] args, _ in
        self.calls.append(args)
        if args.count > 2 && args[1] == "mcp" && args[2] == "get" { return (self.mcpOutput.isEmpty ? 1 : 0, self.mcpOutput) }
        if args.first == "/usr/bin/ditto" {
            try? FileManager.default.createDirectory(atPath: args[2] + "/Contents/MacOS", withIntermediateDirectories: true)
            let plist = try? PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": Installer.appLabel], format: .xml, options: 0)
            FileManager.default.createFile(atPath: args[2] + "/Contents/Info.plist", contents: plist)
            FileManager.default.createFile(atPath: args[2] + "/Contents/MacOS/MacAgency", contents: Data())
        }
        return (0, "")
    }

    init(versions: [String: String] = ["codex": "codex-cli 0.172.0"]) {
        for (agent, version) in versions {
            _ = box.executable("bin/\(Versions.binaries[agent] ?? agent)", "echo '\(version)'")
        }
        box.ctx.environment["PATH"] = [box.base + "/bin", "/usr/bin", "/bin"].joined(separator: ":")
    }

    var home: String { box.base + "/user" }
    func write(_ relative: String, _ value: JSON) { box.write("user/" + relative, value) }
    func read(_ relative: String) -> JSONObject { box.read("user/" + relative)?.object ?? [:] }
    func backups(_ directory: String) -> [String] {
        listDirectory(home + "/" + directory).filter { $0.hasSuffix(".bak") }
    }
}

@Suite struct InstallerTests {
    @Test func installKeepsOtherHooksAndBacksUp() throws {
        let t = InstallBox()
        t.write(".codex/hooks.json", ["hooks": ["Stop": [["hooks": [["type": "command", "command": "other"]]]]], "keep": true])
        let first = try t.installer.installAgent("codex", dryRun: false, replaceClaudebar: false)
        let again = try t.installer.installAgent("codex", dryRun: false, replaceClaudebar: false)
        #expect(first["status"]?.string == "written" && first["hook"]?.string == "codex/v0_172")
        #expect(again["status"]?.string == "unchanged")
        let data = t.read(".codex/hooks.json")
        #expect(data["keep"] == true)
        let stop = data["hooks"]?["Stop"]?.array ?? []
        #expect(stop.first?["hooks"]?.array?.first?["command"]?.string == "other")
        #expect(stop.last?["hooks"]?.array?.first?["command"]?.string?.hasSuffix("macagency-hook --hook codex/v0_172 --event Stop") == true)
        #expect(t.backups(".codex").count == 1)
        let record = Manifest.load(t.box.ctx)["agents"]?["codex"]
        #expect(record?["hook"]?.string == "codex/v0_172" && record?["agent_version"]?.string == "0.172.0")
        // MCP 서버 등록: 에이전트 CLI로, 이 앱 안의 macagency mcp를
        #expect(t.calls.contains { $0.contains("add") && $0.suffix(3) == ["mcp", "--agent", "codex"] })
    }

    @Test func reinstallReplacesOlderCommands() throws {
        let t = InstallBox()
        t.write(".codex/hooks.json", ["hooks": ["Stop": [["hooks": [["type": "command",
                                                                        "command": "/old/bin/macagency-hook --agent codex --event Stop"]]]]]])
        _ = try t.installer.installAgent("codex", dryRun: false, replaceClaudebar: false)
        let commands = Installer.installedCommands(t.read(".codex/hooks.json"), "grouped")
        #expect(commands.count == Hooks.installedEvents(CodexV0_172()).count)
        #expect(commands.allSatisfy { $0.contains("/Applications/MacAgency.app/Contents/MacOS/macagency-hook --hook codex/v0_172") })
    }

    @Test func unsupportedVersionIsRefused() throws {
        let t = InstallBox(versions: ["codex": "9.0.0"])
        #expect(try t.installer.installAgent("codex", dryRun: false, replaceClaudebar: false)["status"]?.string == "unsupported-version")
        #expect(!Files.exists(t.home + "/.codex/hooks.json"))
    }

    @Test func claudebarRefusedThenReplaced() throws {
        let t = InstallBox(versions: ["claude": "2.1.333 (Claude Code)"])
        let claudebar = "/usr/bin/python3 /Users/x/claudebar/permission_hook.py"
        t.write(".claude/settings.json", ["model": "x", "hooks": [
            "PermissionRequest": [["hooks": [["type": "command", "command": .string(claudebar), "timeout": 1900]]]],
            "Stop": [["hooks": [["type": "command", "command": .string(claudebar), "async": true]]]]]])
        #expect(try t.installer.installAgent("claude", dryRun: false, replaceClaudebar: false)["status"]?.string == "refused")
        let replaced = try t.installer.installAgent("claude", dryRun: false, replaceClaudebar: true)
        #expect(replaced["removed"] == ["claudebar:PermissionRequest", "claudebar:Stop"])
        let data = t.read(".claude/settings.json")
        #expect(!JSON.object(data).dumps().contains("claudebar"))
        #expect(data["model"] == "x")
    }

    @Test func flatAndNamedLayoutsRoundTrip() throws {
        let t = InstallBox(versions: ["copilot": "1.0.117", "agy": "1.5.18"])
        // Versions.binaries: antigravity → agy
        _ = t.box.executable("bin/agy", "echo '1.5.18'")
        _ = try t.installer.installAgent("copilot", dryRun: false, replaceClaudebar: false)
        let copilot = t.read(".copilot/hooks/macagency.json")
        #expect(copilot["version"] == 1)
        #expect(copilot["hooks"]?["agentStop"]?.array?.first?["timeoutSec"] == 30)
        t.write(".gemini/config/hooks.json", ["other-hooks": ["Stop": [["hooks": [["command": "x"]]]]]])
        _ = try t.installer.installAgent("antigravity", dryRun: false, replaceClaudebar: false)
        #expect(t.read(".gemini/config/hooks.json")["macagency-notifications"] != nil)
        _ = try t.installer.uninstallAgent("antigravity", dryRun: false)
        _ = try t.installer.uninstallAgent("copilot", dryRun: false)
        #expect(JSON.object(t.read(".gemini/config/hooks.json")) == ["other-hooks": ["Stop": [["hooks": [["command": "x"]]]]]])
        #expect(t.read(".copilot/hooks/macagency.json").isEmpty)
        #expect(Manifest.agents(t.box.ctx).isEmpty)
    }

    @Test func dryRunChangesNothing() throws {
        let t = InstallBox()
        #expect(try t.installer.installAgent("codex", dryRun: true, replaceClaudebar: false)["status"]?.string == "would-write")
        #expect(!Files.exists(t.home + "/.codex/hooks.json"))
        #expect(Manifest.agents(t.box.ctx).isEmpty)
    }

    @Test func mcpOnlyRemovesOurServer() throws {
        let t = InstallBox()
        _ = try t.installer.installAgent("codex", dryRun: false, replaceClaudebar: false)
        t.mcpOutput = "macagency: /somewhere/else/server"  // 사용자가 같은 이름으로 등록한 다른 서버
        #expect(try t.installer.uninstallAgent("codex", dryRun: false)["mcp"]?.string == "absent")
        _ = try t.installer.installAgent("codex", dryRun: false, replaceClaudebar: false)
        t.mcpOutput = "macagency: \(t.installer.cliPath) mcp --agent codex"
        #expect(try t.installer.uninstallAgent("codex", dryRun: false)["mcp"]?.string == "removed")
    }

    @Test func statuslineRespectsExisting() throws {
        let t = InstallBox()
        t.write(".claude/settings.json", ["model": "x"])
        #expect(try t.installer.statusline("install", dryRun: false)["status"]?.string == "written")
        #expect(t.read(".claude/settings.json")["statusLine"]?["command"]?.string?.hasSuffix("macagency-cli statusline") == true)
        #expect(try t.installer.statusline("install", dryRun: false)["status"]?.string == "unchanged")
        #expect(try t.installer.statusline("uninstall", dryRun: false)["status"]?.string == "written")
        #expect(JSON.object(t.read(".claude/settings.json")) == ["model": "x"])
        t.write(".claude/settings.json", ["statusLine": ["type": "command", "command": "my-line"]])
        #expect(throws: CommandError.self) { try t.installer.statusline("install", dryRun: false) }
        #expect(try t.installer.statusline("uninstall", dryRun: false)["status"]?.string == "not-installed")
        // 예전(Python) 상태표시줄 명령도 우리 것으로 본다
        t.write(".claude/settings.json", ["statusLine": ["type": "command", "command": "/x/runtime/bin/macagency-statusline"]])
        #expect(try t.installer.statusline("install", dryRun: false)["status"]?.string == "written")
    }

    @Test func setupCopiesAppAndInstallsEverything() throws {
        let t = InstallBox()
        let downloaded = t.box.base + "/Downloads/MacAgency.app"
        try FileManager.default.createDirectory(atPath: downloaded + "/Contents/MacOS", withIntermediateDirectories: true)
        var lines: [String] = []
        var installer = t.installer
        _ = installer.setup(from: downloaded, statusline: true, emit: { lines.append($0) })
        let installed = t.home + "/Applications/MacAgency.app"
        #expect(t.calls.contains(["/usr/bin/ditto", downloaded, installed + ".installing"]))
        #expect(Files.exists(installed + "/Contents/MacOS/MacAgency") && !Files.exists(installed + ".installing"))
        #expect(t.calls.contains(["/usr/bin/xattr", "-dr", "com.apple.quarantine", installed]))
        #expect(t.calls.contains { $0.first == "/bin/launchctl" && $0.contains("bootstrap") })
        #expect(Files.exists(installer.launchAgentPath))
        #expect(lines.contains { $0.contains("codex") && $0.contains("설치함") })
        // 훅은 ~/Applications의 앱 안을 가리킨다 (내려받은 자리가 아니라)
        let commands = Installer.installedCommands(t.read(".codex/hooks.json"), "grouped")
        #expect(commands.allSatisfy { $0.hasPrefix(installed + "/Contents/MacOS/macagency-hook") })
        #expect(t.read(".claude/settings.json")["statusLine"] != nil)
        // 두 번째(업데이트)는 자동 실행을 다시 시작한다
        t.calls.removeAll()
        _ = installer.setup(from: installed, statusline: false, emit: { _ in })
        #expect(t.calls.contains { $0.first == "/bin/launchctl" && $0.contains("bootout") })
        #expect(!t.calls.contains { $0.first == "/usr/bin/ditto" })  // 이미 그 자리에 있다
    }

    @Test func removeDeletesEverythingButSettings() throws {
        let t = InstallBox()
        var installer = t.installer
        _ = installer.setup(from: t.home + "/Applications/MacAgency.app", statusline: true, emit: { _ in })
        try UserSettings.set("app.width", "460", t.box.ctx)
        installer.remove(emit: { _ in })
        #expect(Installer.installedCommands(t.read(".codex/hooks.json"), "grouped").isEmpty)
        #expect(!Files.exists(installer.launchAgentPath))
        #expect(t.read(".claude/settings.json")["statusLine"] == nil)
        #expect(UserSettings.load(t.box.ctx)["app.width"] == 460)
    }

    @Test func doctorReportsMissingHooks() throws {
        let t = InstallBox()
        _ = try t.installer.installAgent("codex", dryRun: false, replaceClaudebar: false)
        #expect(!t.installer.doctor().contains { $0.subject == "codex" && $0.level == "error" })
        t.write(".codex/hooks.json", [:])
        #expect(t.installer.doctor().contains { $0.subject == "codex" && $0.message.hasPrefix("설정에 훅이 없습니다") })
        #expect(t.installer.doctor().contains { $0.subject == "앱 실행" })  // 메뉴 막대 앱이 떠 있는지
        #expect(!t.installer.doctor(appCheck: false).contains { $0.subject == "앱 실행" })
    }
}
