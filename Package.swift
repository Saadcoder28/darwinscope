// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "darwinscope",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "DarwinScopeTelemetry", targets: ["DarwinScopeTelemetry"]),
        .library(name: "DarwinScopeEngine", targets: ["DarwinScopeEngine"]),
    ],
    targets: [
        // Value types and the TelemetrySource protocol. No system calls, so the app can
        // build against it and supply its own mock source.
        .target(name: "DarwinScopeTelemetry"),
        // Everything that talks to the kernel.
        .target(name: "DarwinScopeEngine", dependencies: ["DarwinScopeTelemetry"]),
        // Command-line front end, also used to compare the engine with ps and vm_stat.
        .executableTarget(name: "dscope", dependencies: ["DarwinScopeEngine"]),
        // Checks kernel behaviour the engine relies on; prints evidence, asserts nothing.
        .executableTarget(name: "FeasibilityChecks"),
        .testTarget(name: "DarwinScopeTelemetryTests", dependencies: ["DarwinScopeTelemetry"]),
        .testTarget(name: "DarwinScopeEngineTests", dependencies: ["DarwinScopeEngine"]),
    ]
)
