// swift-tools-version:6.0
import PackageDescription

#if os(Windows)
let platformProducts: [Product] = []
// The Windows preview can read Codex and edit a local plan. Do not link the sender or continuation channel.
let platformTargets: [Target] = [
    .target(name: "QWSCodex", dependencies: ["QWSCore"],
            exclude: ["AnchorExecutor.swift", "AnchorSender.swift", "CodexEnvironment.swift", "ContinuationChannel.swift",
                      "ContinuationRunner.swift", "StatusService.swift", "ThreadInspector.swift"],
            sources: ["AppServerClient.swift", "CodexRuntime.swift", "CodexStatusReader.swift"]),
    .executableTarget(name: "smoo", dependencies: ["QWSCore", "QWSCodex"], path: "Sources/WindowsCLI"),
]
#else
let platformProducts: [Product] = [.executable(name: "QWSApp", targets: ["QWSApp"])]
let platformTargets: [Target] = [
    .target(name: "QWSCodex", dependencies: ["QWSCore"]),
    .executableTarget(name: "smoo", dependencies: ["QWSCore", "QWSCodex"]),
    .executableTarget(name: "QWSApp", dependencies: ["QWSCore", "QWSCodex"]),
    .testTarget(name: "QWSCodexTests", dependencies: ["QWSCore", "QWSCodex"]),
]
#endif

let package = Package(
    name: "QuotaWindowScheduler",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "QWSCore", targets: ["QWSCore"]),
        .library(name: "QWSCodex", targets: ["QWSCodex"]),
        .executable(name: "smoo", targets: ["smoo"]),
    ] + platformProducts,
    targets: [
        .target(name: "QWSCore"),
        .testTarget(name: "QWSCoreTests", dependencies: ["QWSCore"]),
    ] + platformTargets,
    swiftLanguageModes: [.v5]
)
