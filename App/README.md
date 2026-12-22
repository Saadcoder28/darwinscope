# DarwinScope app

The SwiftUI app, kept in its own package so the engine at the repository root builds without
SwiftUI. It sees the engine only through the `DarwinScopeTelemetry` interfaces.

```bash
App/Scripts/swift.sh test
```

The script also works without Xcode: it selects a macOS 26 SDK, because the 27 SDK's `@State`
macro ships only with Xcode, and it adds the Swift Testing plugin to the search path.

## Core (`DarwinScopeAppCore`)

| Type | Role |
|---|---|
| `MonitorModel` | Main-actor state: runs one sampling session and feeds the views |
| `TelemetryHistory` | Bounded history: 3,600 system points, 300 per live process |
| `Downsampling` | Reduces a series for drawing but keeps each bucket's extremes, so spikes stay |
| `ProcessQuery` | Search, scope and sort for the process list |
| `MockTelemetrySource` | Seeded, invented telemetry for tests and UI work |

Rules the views rely on:

- A value that was not measured is `nil` and shown as "—", never as zero.
- A dropped snapshot, a pause or an interval change breaks the chart line.
- A process is identified by PID and start time, because PIDs are reused.
