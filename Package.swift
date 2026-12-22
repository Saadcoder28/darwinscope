// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "darwinscope",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "DarwinScopeTelemetry", targets: ["DarwinScopeTelemetry"]),
    ],
    targets: [
        // Value types and the TelemetrySource protocol. No system calls, so the app can
        // build against it and supply its own mock source.
        .target(name: "DarwinScopeTelemetry"),
        // Checks kernel behaviour the engine relies on; prints evidence, asserts nothing.
        .executableTarget(name: "FeasibilityChecks"),
        .testTarget(name: "DarwinScopeTelemetryTests", dependencies: ["DarwinScopeTelemetry"]),
    ]
)
