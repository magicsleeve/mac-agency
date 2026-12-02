// swift-tools-version:5.9
// MacAgency 핵심 로직(Swift). Python 구현(macagency/)을 단계적으로 옮긴다. 1단계: 훅 실행 경로.
import PackageDescription

let package = Package(
    name: "MacAgencyCore",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "MacAgencyCore", targets: ["MacAgencyCore"]),
        .executable(name: "macagency-hook", targets: ["macagency-hook"]),
    ],
    targets: [
        .target(name: "MacAgencyCore"),
        .executableTarget(name: "macagency-hook", dependencies: ["MacAgencyCore"]),
        .testTarget(name: "MacAgencyCoreTests", dependencies: ["MacAgencyCore"], exclude: ["Golden"]),
    ]
)
