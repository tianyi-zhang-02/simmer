# Contributing to Bench

Bench is a SwiftUI and AppKit app built directly with `swiftc`. There is
no Xcode project and no package manager.

## Build and test

Use macOS 13 or later with Apple Command Line Tools. Run from the
repository root.

```sh
./build.sh test
./build.sh
codesign --verify --strict Bench.app
open Bench.app
```

`build.sh` links the WidgetCore library and the C sampler, copies the
Python helpers into the bundle and signs the app ad hoc. It builds for the
architecture of the machine it runs on. `build.sh test` builds and runs the
Swift test binaries and the Python suites without touching `Bench.app`.
Opening the bundle while an older instance runs may only focus that
instance. Quit it first, after checking that no transfer is active.

## Layout

- `Sources/WidgetCore` is the testable core: configuration, sampling,
  the SSH collector, the run registry, training logs, the W&B cache and
  finish estimates.
- `Sources/Monitor` is the app: the desktop card, the dashboard, charts,
  transfers and notifications.
- `Sources/Agent` is `monitorctl`, the JSON command line described in
  [AGENT-USAGE.md](AGENT-USAGE.md).
- `Sources/Metrics` is the C sampler.
- `Sources/Widget` is the system desktop widget, a sandboxed extension
  built into `Bench.app/Contents/PlugIns`. It shares one file with the
  core, `WidgetCore/WidgetStatus.swift`, and reads the status the app
  writes. It cannot use the rest of the core.
- `Resources` holds the Python helpers. They read logs and move files,
  locally or over SSH from standard input. Nothing is installed remotely.
- `Tests` holds the Swift test programs and Python unit tests.
- `docs` is the website served by GitHub Pages.

Some internal names predate the name Bench: the executable is `Monitor`,
the bundle identifier is `local.widgetframework.monitor` and data lives in
`~/Library/Application Support/WidgetFramework`. Renaming them would cut
existing installs off from their history, so leave them unless the change
comes with a migration.

## Conventions

- Code, comments and documents are in English.
- Never print a key, token or command line that may contain one. Never
  upload a local file. The W&B reader for a remote login runs on the SSH
  host and the key stays there.
- A dropped connection, a missing reading and a full progress bar are not
  evidence that a run ended. Only a process exit or an explicit report is.
- Missing data is different from zero. Charts leave gaps.
- Keep estimates and confirmed endings apart.
  `WidgetCore/Forecast.swift` holds the pace estimate and the plan for
  notices. `Monitor/RunForecasts.swift` refreshes logs and schedules the
  notices. `Monitor/ExperimentMonitor.swift` reports verified exits.
- `Forecast.estimate` averages the pace over the latest half of the run by
  time, takes one unmatched long gap off the clock first, and never states
  a margin under a quarter of the time left. `Resources/training_log.py`
  supplies the budget, the epoch of each point and the age of the log.
  Backtest a change to the estimate against recorded runs before trusting it.

## Comparing runs

- Experiments → select two to four runs → Compare → Training.
- Sources/Monitor/CompareRuns.swift owns the sheet, resource plots and
  shared run colors. TrainingView.swift owns the training summary, metric
  selection, plots, drag interaction and parameter popover.
- Sources/Monitor/ComparisonTools.swift holds parameter difference filtering,
  axis range mapping, exponential smoothing and extrema-preserving decimation.
  It also holds edge-crossing samples, drawing limits and hover lookup.
  Tests/ComparisonTests/main.swift exercises this logic through build.sh test.
- Step hover needs the exact step. Elapsed hover reads each run's closest
  sample within its lower-median logging interval, or 1% of the visible
  range if larger. Plot titles show the recorded range in view. Drawing
  limits are padded separately and include where a line crosses an edge.
- Defaults include training or validation plots and learning rate. The
  policy-training preset uses policy loss and RLHF reward. Metrics supports
  multiple selections including custom W&B keys. Change the split to return
  to defaults. The final odd plot spans both columns. Zoom is shared across
  the visible plots. Double-click or Reset zoom restores the full range.
- Smoothing is per run in logged sample order on the chosen axis. It is
  applied before clipping and downsampling. Hover, raw statistics and stored
  data must stay unchanged. Missing data is distinct from zero.
- Parameter differences compare saved strings, including a missing value
  versus a populated one. Multiple runs default to differences only. One
  run shows all available parameters. The filter searches parameter names.
- View choices last only while the sheet is open.


## Checking the interface

The app can render itself from fixtures and write images to `.build`.

```sh
Bench.app/Contents/MacOS/Monitor --check --check-demo --check-forecast
Bench.app/Contents/MacOS/Monitor --check --check-demo --check-compare --check-training
Bench.app/Contents/MacOS/Monitor --check --check-demo --check-compare --check-training --four
Bench.app/Contents/MacOS/Monitor --check --check-demo --check-charts
Bench.app/Contents/MacOS/Monitor --check --check-demo --check-appearance --check-display
```

`--check` starts no polling, sends no notification and leaves the transfer
queue alone. `--check-demo` swaps in a placeholder host and placeholder
apps. Without it the images show your own SSH aliases, apps and load, so
never share those. `--four` renders four runs in the dark appearance.
`--check-appearance` captures the Settings sheet, on its Display pane when
`--check-display` is added.
Fixtures show layout. They do not prove that real logs can be read.

A copy of the app built somewhere else carries the desktop widget too, and
macOS may register the widget from that copy. Delete `Contents/PlugIns`
from a throwaway copy and sign it again before you launch it. The widget
itself can only be checked by eye, in the system's widget gallery.

For manual checks of the comparison sheet, compare two cached runs, look at
Parameters with the filter on and off, select one metric and then four,
zoom by dragging in both directions, reset, and compare smoothing at zero
and 65 percent. Check Step and Elapsed, both appearances, negative metrics,
sparse series and a run with a single point.

## Changes

Keep a change small enough to review, run `./build.sh test`, and say what
you checked and what you could not. Screenshots in an issue or pull
request should come from `--check-demo`.
