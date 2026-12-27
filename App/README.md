# DarwinScope app

The SwiftUI app, kept in its own package so the engine at the repository root builds without
SwiftUI. The core and interface code see only the `DarwinScopeTelemetry` interfaces; the
executable is the one place that links the engine.

```bash
App/Scripts/swift.sh test             # build and test
App/Scripts/swift.sh run DarwinScope  # run from the terminal
App/Scripts/bundle.sh                 # build App/.build/DarwinScope.app
```

The app shows live data from this Mac. Start it with `--sample-data` to show invented data
instead, for screenshots and demonstrations that must not reveal real process names:

```bash
App/Scripts/swift.sh run DarwinScope --sample-data
```

`--screen <name>` opens the app on another screen than the dashboard: `processes`, `history`,
`diagnostics` or `profile`. Any other name ends the app with an error.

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
| `ProfileModel` | Main-actor state of the Profile screen: runs one profile at a time |
| `MockProfileSource` | Invented profiles for tests and UI work, starts no program |

Rules the views rely on:

- A value that was not measured is `nil` and shown as "—", never as zero.
- A dropped snapshot, a pause, an interval change or system sleep breaks the chart line.
- The engine refreshes CPU load at most every 250 ms and memory about once a second. At the
  500 ms setting, memory values therefore repeat.
- A process is identified by PID and start time, because PIDs are reused.

## Inspection limits

Thread inspection goes through `InspectionPolicy`, which `MonitorModel` checks before it calls the
engine. The app allows nothing on live data for now. Later it should allow only the folder that
holds the project's own test workloads. The process list and its basic CPU and memory totals are not
affected.

## Saved history

Live runs save CPU, memory, compressor and swap totals to
`~/Library/Application Support/DarwinScope/history.sqlite`, readable by its owner only. The
engine's `DarwinScopeStore` keeps one-second values for an hour, ten-second averages for a day and
one-minute averages for 30 days. Processes are not saved, because their names are personal data.
Quitting waits for the last readings to be written. The History screen can delete everything.

Sample data is never saved. For development runs, use another folder:

```bash
App/Scripts/swift.sh run DarwinScope --history-folder /tmp/darwinscope-history
```

## Diagnostics

The Diagnostics screen lists what the engine's `BottleneckDetector` finds in the snapshots. The
engine owns the rules and limits, and `Finding.swift` here holds the wording. Each finding shows its
latest and highest value, its limit and how long it has lasted. Sample data uses
`SampleFindingDetector`, which reacts at once so that a demonstration does not have to wait.

While the pointer is over the list, the rows keep their places so that a button does not move just
before a click. Their values still update, and a note counts the findings that are not listed yet.

## Profile

The Profile screen starts one of the project's own test programs, samples it through the engine's
`ProfileSource`, and ends it. It shows each function's share of time, the sampling rate as it
changes, the number of samples and what the sampling costs. `ProfileTarget.testPrograms` is the
whole list of programs it can start, and the app has no way to choose another. The programs are
built along with the app and lie next to it, in the bundle too. Sample data uses
`MockProfileSource`.

The rate is worked out from the sample counts of consecutive reports, about a second apart, so
faster changes are averaged.

## Reports

The Export button in the toolbar, or Export in the File menu, saves this session, as far as it is still in memory, to a file the
person chooses: a Markdown summary, or JSON with every reading. Process names are left out unless
the person includes them. Values that were not measured are missing from the JSON, never zero.

## Interface (`DarwinScopeUI`)

`RootView` holds the sidebar, the sampling controls and a banner that stays up while the data is
invented. `TimeSeriesChart` is the shared chart: one series, a crosshair on hover, gaps where
nothing was measured.

The dashboard shows network traffic for the whole Mac: received and sent over all adapters, and the
interfaces that have carried anything. macOS offers no supported way to read it per process.

The History screen shows this session's readings from memory, as charts or as a table. It can
also show averages for the last day, week or 30 days, which are saved on disk.

Accessibility rules:

- Every tile, meter and chart has a spoken label and value. Charts read out the latest, lowest
  and highest values.
- Status is an icon and a word, never color alone.
- Light and dark colors are chosen separately. Text never takes a series color.

`LiveDataTests` runs the model on the real engine and checks that the readings are plausible. It
never prints process names.

`RenderingTests` draws each screen offscreen in both appearances and fails if one is blank. It
does not judge the layout. To look at the images, set `DARWINSCOPE_RENDER_DIR` to a folder.

`RedrawCostTests` prints what one more snapshot costs to show, and runs only when
`DARWINSCOPE_BENCH` is set. Compare instructions rather than CPU time, which also depends on how
fast the cores are running.

`MemoryGrowthTests` prints how much memory live charts gather over many updates, and runs only when
`DARWINSCOPE_GROWTH` is set. `TimeSeriesChart` plots times and values as positions from 0 to 1, because
memory grew in this test whenever a scale changed. It also draws its own grid lines and labels: the axes of
Swift Charts keep memory in a window that is shown, which this test does not cover.
