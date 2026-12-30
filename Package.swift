// swift-tools-version:6.0
import PackageDescription

#if os(Windows)
let platformProducts: [Product] = []
let platformTargets: [Target] = [
    .target(name: "QWSCodex", dependencies: ["QWSCore"], exclude: ["CodexEnvironment.swift", "StatusService.swift"],
            linkerSettings: [.linkedLibrary("bcrypt")]),
    .executableTarget(name: "smoo", dependencies: ["QWSCore", "QWSCodex"], path: "Sources/WindowsCLI"),
    .testTarget(name: "QWSCodexTests", dependencies: ["QWSCore", "QWSCodex"], exclude: ["CodexAdapterTests.swift"]),
]
#else
let platformProducts: [Product] = [.executable(name: "QWSApp", targets: ["QWSApp"])]
let platformTargets: [Target] = [
    .target(name: "QWSCodex", dependencies: ["QWSCore"]),
    .executableTarget(name: "smoo", dependencies: ["QWSCore", "QWSCodex"]),
    .executableTarget(name: "QWSApp", dependencies: ["QWSCore", "QWSCodex"]),
    .testTarget(name: "QWSAppTests", dependencies: ["QWSApp", "QWSCore"]),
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
