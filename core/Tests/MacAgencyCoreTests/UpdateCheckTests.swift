import Foundation
import Testing
@testable import MacAgencyCore

@Suite(.serialized) struct UpdateCheckTests {
    @Test func comparesVersions() {
        #expect(UpdateCheck.isNewer("v0.0.5", than: "0.0.4"))
        #expect(UpdateCheck.isNewer("0.1", than: "0.0.9"))
        #expect(UpdateCheck.isNewer("v0.0.4.1", than: "0.0.4"))
        #expect(!UpdateCheck.isNewer("v0.0.4", than: "0.0.4"))
        #expect(!UpdateCheck.isNewer("0.0.3", than: "0.0.4"))
        #expect(!UpdateCheck.isNewer("", than: "0.0.4"))
    }

    @Test func showsNewerReleaseFromCache() {
        let box = Sandbox()
        box.write("home/update-check.json", ["fetched_at": .double(Files.now), "latest": "v0.0.9",
                                             "url": "https://github.com/magicsleeve/mac-agency/releases/tag/v0.0.9"])
        #expect(UpdateCheck.state(current: "0.0.4", box.ctx) == ["version": "0.0.9",
                                                               "url": "https://github.com/magicsleeve/mac-agency/releases/tag/v0.0.9"])
        #expect(UpdateCheck.state(current: "0.0.9", box.ctx) == .null)
        // 다른 곳 주소는 열지 않는다
        box.write("home/update-check.json", ["fetched_at": .double(Files.now), "latest": "v0.0.9", "url": "https://evil.example/x"])
        #expect(UpdateCheck.state(current: "0.0.4", box.ctx)["url"] == .string(UpdateCheck.releasesURL))
        // 설정을 끄면 보이지 않는다
        _ = try? UserSettings.set("app.update_check", "false", box.ctx)
        #expect(UpdateCheck.state(current: "0.0.4", box.ctx) == .null)
    }

    @Test func bugReportHasVersionsButNoLog() {
        let box = Sandbox()
        box.write("home/installed.json", ["schema": 1, "agents": ["claude": ["agent_version": "2.1.340", "hook": "claude/v2_1"]]])
        let body = BugReport.body(box.ctx)
        #expect(body.contains("MacAgency \(Pending.version)"))
        #expect(body.contains("- claude 2.1.340 · hook claude/v2_1"))
        let url = BugReport.url(box.ctx)?.absoluteString ?? ""
        #expect(url.hasPrefix("https://github.com/magicsleeve/mac-agency/issues/new?labels=bug&body="))
        #expect(url.count < 8000)
    }

    @Test func refreshParsesRelease() {
        let box = Sandbox()
        let original = UpdateCheck.fetcher
        defer { UpdateCheck.fetcher = original }
        UpdateCheck.fetcher = { (200, Data(#"{"tag_name": "v1.2.3", "html_url": "https://github.com/magicsleeve/mac-agency/releases/tag/v1.2.3"}"#.utf8)) }
        #expect(UpdateCheck.refresh(box.ctx)["latest"] == "v1.2.3")
        UpdateCheck.fetcher = { (403, nil) }
        #expect(UpdateCheck.refresh(box.ctx)["error"] == "http-403")
    }
}
