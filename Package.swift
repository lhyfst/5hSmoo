// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "QuotaWindowScheduler",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "QWSCore", targets: ["QWSCore"]),
        .library(name: "QWSCodex", targets: ["QWSCodex"]),
        .executable(name: "smoo", targets: ["smoo"]),
        .executable(name: "QWSApp", targets: ["QWSApp"]),
    ],
    targets: [
        .target(name: "QWSCore"),
        .target(name: "QWSCodex", dependencies: ["QWSCore"]),
        .executableTarget(name: "smoo", dependencies: ["QWSCore", "QWSCodex"]),
        .executableTarget(name: "QWSApp", dependencies: ["QWSCore", "QWSCodex"]),
        .testTarget(name: "QWSCoreTests", dependencies: ["QWSCore"]),
        .testTarget(name: "QWSCodexTests", dependencies: ["QWSCodex"]),
    ],
    swiftLanguageModes: [.v5]
)
