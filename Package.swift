// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "parry",
    platforms: [.macOS(.v27)],
    targets: [
        .target(name: "ParryCore"),
        .executableTarget(name: "parry", dependencies: ["ParryCore"]),
        .testTarget(name: "ParryCoreTests", dependencies: ["ParryCore", "parry"]),
    ],
    swiftLanguageModes: [.v5]
)
