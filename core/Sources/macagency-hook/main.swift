import Foundation
import MacAgencyCore

// 에이전트 훅 진입점: macagency-hook --hook <agent/module> --event <이벤트>
// 설치기가 에이전트 버전에 맞는 변환기를 골라 --hook으로 고정해 둔다. 어떤 오류가 나도 exit 0(fail-open).

func argument(_ name: String) -> String? {
    let args = CommandLine.arguments
    guard let index = args.firstIndex(of: name), index + 1 < args.count else { return nil }
    return args[index + 1]
}

guard let hook = argument("--hook"), let event = argument("--event") else {
    // 2로 끝내면 Claude Code가 "차단"으로 읽어 도구 호출이 막힌다. 훅 명령이 깨져도 에이전트는 막지 않는다
    FileHandle.standardError.write(Data("usage: macagency-hook --hook <agent/module> --event <event>\n".utf8))
    exit(0)
}
let ctx = Context(executable: Bundle.main.executablePath ?? CommandLine.arguments[0])
let input = FileHandle.standardInput.readDataToEndOfFile()
if let output = HookRunner.run(hook: hook, event: event, input: input, ctx) {
    FileHandle.standardOutput.write(Data(output.utf8))
}
exit(0)
