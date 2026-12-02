// swift-tools-version:5.9
// MacAgency: 핵심 로직(MacAgencyCore), 에이전트 훅(macagency-hook), 설치기·MCP 서버·상태표시줄 명령(macagency-cli),
// 메뉴 막대 앱(MacAgency). app/package.sh가 한 앱(MacAgency.app)으로 묶는다.
import PackageDescription

let package = Package(
    name: "MacAgencyCore",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "MacAgencyCore", targets: ["MacAgencyCore"]),
        .executable(name: "macagency-hook", targets: ["macagency-hook"]),
        // 앱 실행 파일 MacAgency와 대소문자만 다르면 같은 파일이 된다(APFS 기본). 그래서 -cli를 붙인다
        .executable(name: "macagency-cli", targets: ["macagency-cli"]),
        .executable(name: "MacAgency", targets: ["MacAgencyApp"]),
    ],
    targets: [
        .target(name: "MacAgencyCore"),
        .executableTarget(name: "macagency-hook", dependencies: ["MacAgencyCore"]),
        .executableTarget(name: "macagency-cli", dependencies: ["MacAgencyCore"]),
        // 메뉴 막대 앱 (app/build.sh가 MacAgency.app으로 묶는다)
        .executableTarget(name: "MacAgencyApp", dependencies: ["MacAgencyCore"]),
        .testTarget(name: "MacAgencyCoreTests", dependencies: ["MacAgencyCore"], exclude: ["Golden"]),
    ]
)
