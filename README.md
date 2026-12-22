# DarwinScope

A native system profiler and performance observability engine for macOS on Apple Silicon.

Status: early development (milestone M0/M1). Nothing here has been benchmarked yet; results will be
published only with the raw data and the method that produced them.

## Layout

| Path | Contents |
| --- | --- |
| `Sources/DarwinScopeTelemetry` | Shared interface: snapshot value types and the `TelemetrySource` protocol. No system calls. |
| `Sources/DarwinScopeEngine` | Collectors and `LiveTelemetrySource`. The only module that calls the kernel. |
| `Sources/DarwinScopeStore` | Aggregated history in a local SQLite database. |
| `Sources/dscope` | Command-line front end: `swift run -c release dscope --help`. |
| `Sources/FeasibilityChecks` | Prints the kernel behaviour the engine relies on. |
| `App/` | SwiftUI application (separate workstream) |
| `docs/` | Research, architecture and methodology (separate workstream) |

## Building

Requires macOS 15 or later and a Swift 6 toolchain. The Command Line Tools are enough for the
packages at the repository root.

```sh
swift build
scripts/test.sh
```

`scripts/test.sh` is a thin wrapper around `swift test` that also works without full Xcode.
