// swift-tools-version: 6.0
import PackageDescription

// The app is its own package so that the engine at the repository root builds and tests
// without SwiftUI. It uses the engine only through the products declared there.
let package = Package(
    name: "DarwinScopeApp",
    platforms: [.macOS(.v15)],
    dependencies: [
        .package(name: "darwinscope", path: ".."),
    ],
    targets: [
        // Monitoring state, history, queries and formatting. No SwiftUI, so all of it is
        // testable without a window.
        .target(
            name: "DarwinScopeAppCore",
            dependencies: [
                .product(name: "DarwinScopeTelemetry", package: "darwinscope"),
                .product(name: "DarwinScopeStore", package: "darwinscope"),
            ]
        ),
        .target(name: "DarwinScopeUI", dependencies: ["DarwinScopeAppCore"]),
        // The only target that links the engine, so nothing else can read the system.
        .executableTarget(
            name: "DarwinScope",
            dependencies: [
                "DarwinScopeUI",
                .product(name: "DarwinScopeEngine", package: "darwinscope"),
                .product(name: "DarwinScopeDiagnostics", package: "darwinscope"),
                // Only so that they are built next to the app, which starts them to profile them.
                .product(name: "SyntheticWorkload", package: "darwinscope"),
                .product(name: "PhaseWorkload", package: "darwinscope"),
                .product(name: "AlgorithmWorkload", package: "darwinscope"),
            ]
        ),
        .testTarget(name: "DarwinScopeAppCoreTests", dependencies: ["DarwinScopeAppCore"]),
        .testTarget(name: "DarwinScopeUITests", dependencies: ["DarwinScopeUI"]),
        .testTarget(
            name: "LiveDataTests",
            dependencies: [
                "DarwinScopeAppCore",
                .product(name: "DarwinScopeEngine", package: "darwinscope"),
                .product(name: "DarwinScopeDiagnostics", package: "darwinscope"),
                .product(name: "SyntheticWorkload", package: "darwinscope"),
                .product(name: "PhaseWorkload", package: "darwinscope"),
                .product(name: "AlgorithmWorkload", package: "darwinscope"),
            ]
        ),
    ]
)
