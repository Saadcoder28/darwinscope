// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "darwinscope",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "DarwinScopeTelemetry", targets: ["DarwinScopeTelemetry"]),
        .library(name: "DarwinScopeEngine", targets: ["DarwinScopeEngine"]),
        .library(name: "DarwinScopeStore", targets: ["DarwinScopeStore"]),
        .library(name: "DarwinScopeDiagnostics", targets: ["DarwinScopeDiagnostics"]),
        // For programs that want to be profiled: they call ds_hand_over_task when they start.
        .library(name: "CDarwinShim", targets: ["CDarwinShim"]),
        // Test programs that the app starts and profiles.
        .executable(name: "SyntheticWorkload", targets: ["SyntheticWorkload"]),
        .executable(name: "PhaseWorkload", targets: ["PhaseWorkload"]),
        .executable(name: "AlgorithmWorkload", targets: ["AlgorithmWorkload"]),
    ],
    targets: [
        // Value types and the TelemetrySource protocol. No system calls, so the app can
        // build against it and supply its own mock source.
        .target(name: "DarwinScopeTelemetry"),
        // Everything that talks to the kernel.
        .target(name: "DarwinScopeEngine", dependencies: ["DarwinScopeTelemetry", "CDarwinShim", "SamplingPolicies"]),
        // C code for what Swift cannot do safely, such as working while a thread is suspended.
        .target(name: "CDarwinShim"),
        // Test program for the stack sampler, with functions that use known shares of CPU time.
        .executableTarget(name: "SyntheticWorkload", dependencies: ["CDarwinShim"]),
        // Workloads for the sampling experiments, which log what they really did.
        .target(name: "WorkloadSupport", dependencies: ["CDarwinShim"]),
        .executableTarget(name: "PhaseWorkload", dependencies: ["WorkloadSupport"]),
        .executableTarget(name: "AlgorithmWorkload", dependencies: ["WorkloadSupport"]),
        .executableTarget(name: "BurstWorkload", dependencies: ["WorkloadSupport"]),
        // When to take the next stack sample. Pure functions, so they also run in replay.
        .target(name: "SamplingPolicies"),
        // Aggregated history in SQLite. Works with snapshots from any source.
        .target(name: "DarwinScopeStore", dependencies: ["DarwinScopeTelemetry"]),
        // Finds bottlenecks in snapshots from any source.
        .target(name: "DarwinScopeDiagnostics", dependencies: ["DarwinScopeTelemetry"]),
        .testTarget(name: "DarwinScopeDiagnosticsTests", dependencies: ["DarwinScopeDiagnostics"]),
        // Command-line front end, also used to compare the engine with ps and vm_stat.
        // The workloads are only there so that `dscope profile` finds them next to itself.
        .executableTarget(name: "dscope", dependencies: [
            "DarwinScopeEngine", "DarwinScopeDiagnostics", "DarwinScopeStore", "SyntheticWorkload", "PhaseWorkload", "AlgorithmWorkload",
        ]),
        // Checks kernel behaviour the engine relies on; prints evidence, asserts nothing.
        .executableTarget(name: "FeasibilityChecks"),
        // Measures what one stack sample costs the profiler and its target.
        .executableTarget(name: "StackBenchmark", dependencies: ["DarwinScopeEngine", "SyntheticWorkload"]),
        // Plans, conditions and data of the sampling experiments.
        .target(name: "ExperimentSupport", dependencies: ["DarwinScopeEngine", "SamplingPolicies"]),
        // Runs the experiments of docs/research/experiment-methodology.md.
        .executableTarget(name: "ExperimentRunner", dependencies: ["ExperimentSupport", "PhaseWorkload", "AlgorithmWorkload", "BurstWorkload", "dscope"]),
        .testTarget(name: "ExperimentSupportTests", dependencies: ["ExperimentSupport"]),
        // Whether sampling disturbs the counters that the adaptive policy reacts to.
        .executableTarget(name: "CounterCheck", dependencies: ["DarwinScopeEngine", "ExperimentSupport", "SamplingPolicies", "PhaseWorkload", "AlgorithmWorkload"]),
        .testTarget(name: "SamplingPoliciesTests", dependencies: ["SamplingPolicies"]),
        .testTarget(name: "DarwinScopeTelemetryTests", dependencies: ["DarwinScopeTelemetry"]),
        .testTarget(name: "DarwinScopeEngineTests", dependencies: ["DarwinScopeEngine", "DarwinScopeDiagnostics", "ExperimentSupport", "SyntheticWorkload", "PhaseWorkload", "AlgorithmWorkload", "BurstWorkload", "SamplingPolicies"]),
        // Measures what history costs to record, store and read, with synthetic snapshots.
        .executableTarget(name: "StoreBenchmark", dependencies: ["DarwinScopeStore"]),
        .testTarget(name: "DarwinScopeStoreTests", dependencies: ["DarwinScopeStore"]),
    ]
)
