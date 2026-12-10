import Foundation
import Testing
@testable import MacAgencyCore

/// agy -p "/usage" --output-format json 실측 출력 (1.5.21). agy usage --json(1.5.28)도 같은 형식
@Test func antigravityQuotaFromAgy() throws {
    let line = #"{"conversation_id":"","status":"SUCCESS","response":"Gemini Models\tWeekly Limit Remaining\t100%\t2026-12-15T15:16:47Z\n","duration_seconds":0,"num_turns":0,"usage":{"input_tokens":0},"command":{"name":"usage","data":{"description":"…","groups":[{"name":"Gemini Models","description":"Models within this group: Gemini 4 Hydrogen","buckets":[{"id":"gemini-weekly","name":"Weekly Limit Remaining","window":"weekly","remaining_fraction":0.75,"reset_time":"2026-12-15T15:16:47Z"}]}]}}}"#
    let data = try #require(try JSON.parse(line).object)
    let buckets = try #require(AntigravityQuota.parse(data)?.array)
    #expect(buckets.count == 1 && buckets[0]["group"] == "Gemini Models" && buckets[0]["remaining_fraction"]?.double == 0.75)
    #expect(AntigravityQuota.parse(["status": "SUCCESS"]) == nil)

    let box = Sandbox()
    let now = Files.now
    box.write("home/usage/antigravity-cli.json", ["data": ["buckets": .array(buckets)], "fetched_at": .double(now)])
    let row = try #require(Usage.forAgent("antigravity", box.ctx).first)
    #expect(row["label"] == "주간" && row["percent"]?.double == 25 && row["note"] == "Gemini Models")
    #expect(row["resets_at"]?.double == Usage.parseDate("2026-12-15T15:16:47+00:00"))
    box.write("home/usage/antigravity-cli.json", ["error": "login-needed", "fetched_at": .double(now)])
    #expect(Usage.forAgent("antigravity", box.ctx).first?["note"] == "agy 로그인이 필요해요")
    try UserSettings.set("usage.antigravity_cli", "false", box.ctx)
    #expect(Usage.forAgent("antigravity", box.ctx).first?["percent"] == .null)
}
