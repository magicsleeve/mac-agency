// swift-tools-version:5.9
// MacAgency 핵심 로직(Swift)과 메뉴 막대 앱. Python 구현(macagency/)을 단계적으로 옮긴다.
// 1단계: 훅 실행 경로. 2단계: 메뉴 막대 앱이 쓰는 부분(화면 상태·사용량·설정·고정·새 세션·응답).
import PackageDescription

let package = Package(
    name: "MacAgencyCore",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "MacAgencyCore", targets: ["MacAgencyCore"]),
        .executable(name: "macagency-hook", targets: ["macagency-hook"]),
        .executable(name: "macagency", targets: ["macagency"]),
        .executable(name: "MacAgency", targets: ["MacAgencyApp"]),
    ],
    targets: [
        .target(name: "MacAgencyCore"),
        .executableTarget(name: "macagency-hook", dependencies: ["MacAgencyCore"]),
        .executableTarget(name: "macagency", dependencies: ["MacAgencyCore"]),
        // 메뉴 막대 앱 (app/build.sh가 MacAgency.app으로 묶는다)
        .executableTarget(name: "MacAgencyApp", dependencies: ["MacAgencyCore"]),
        .testTarget(name: "MacAgencyCoreTests", dependencies: ["MacAgencyCore"], exclude: ["Golden"]),
    ]
)
