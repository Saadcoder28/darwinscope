// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "darwinscope",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "DarwinScopeTelemetry", targets: ["DarwinScopeTelemetry"]),
        .library(name: "DarwinScopeEngine", targets: ["DarwinScopeEngine"]),
        .library(name: "DarwinScopeStore", targets: ["DarwinScopeStore"]),
    ],
    targets: [
        // Value types and the TelemetrySource protocol. No system calls, so the app can
        // build against it and supply its own mock source.
        .target(name: "DarwinScopeTelemetry"),
        // Everything that talks to the kernel.
        .target(name: "DarwinScopeEngine", dependencies: ["DarwinScopeTelemetry"]),
        // Aggregated history in SQLite. Works with snapshots from any source.
        .target(name: "DarwinScopeStore", dependencies: ["DarwinScopeTelemetry"]),
        // Command-line front end, also used to compare the engine with ps and vm_stat.
        .executableTarget(name: "dscope", dependencies: ["DarwinScopeEngine"]),
        // Checks kernel behaviour the engine relies on; prints evidence, asserts nothing.
        .executableTarget(name: "FeasibilityChecks"),
        // Measures what history costs to record, store and read, with synthetic snapshots.
        .executableTarget(name: "StoreBenchmark", dependencies: ["DarwinScopeStore"]),
        .testTarget(name: "DarwinScopeTelemetryTests", dependencies: ["DarwinScopeTelemetry"]),
        .testTarget(name: "DarwinScopeStoreTests", dependencies: ["DarwinScopeStore"]),
        .testTarget(name: "DarwinScopeEngineTests", dependencies: ["DarwinScopeEngine"]),
    ]
)
