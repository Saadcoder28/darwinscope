# DarwinScope app

The SwiftUI app, kept in its own package so the engine at the repository root builds without
SwiftUI. It sees the engine only through the `DarwinScopeTelemetry` interfaces.

```bash
App/Scripts/swift.sh test             # build and test
App/Scripts/swift.sh run DarwinScope  # run from the terminal
App/Scripts/bundle.sh                 # build App/.build/DarwinScope.app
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

## Inspection limits

Thread inspection goes through `InspectionPolicy`, which `MonitorModel` checks before it calls the
engine. The default allows nothing. Live builds should allow only the folder that holds the
project's own test workloads. The process list and its basic CPU and memory totals are not
affected.

## Interface (`DarwinScopeUI`)

`RootView` holds the sidebar, the sampling controls and a banner that stays up while the data is
invented. `TimeSeriesChart` is the shared chart: one series, a crosshair on hover, gaps where
nothing was measured.

The History screen shows what is still in memory, as charts or as a table of every reading.
Nothing is written to disk yet, so history ends when the app quits.

Accessibility rules:

- Every tile, meter and chart has a spoken label and value. Charts read out the latest, lowest
  and highest values.
- Status is an icon and a word, never color alone.
- Light and dark colors are chosen separately. Text never takes a series color.

`RenderingTests` draws each screen offscreen in both appearances and fails if one is blank. It
does not judge the layout. To look at the images, set `DARWINSCOPE_RENDER_DIR` to a folder.
