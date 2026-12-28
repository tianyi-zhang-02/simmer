# Contributing to Simmer

Simmer is a SwiftUI and AppKit app built directly with `swiftc`. There is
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
- `Tests` holds the Swift test programs and Python unit tests. The queue
  tests build `LibraryView.swift` and `Style.swift` with the transfer
  sources and without the rest of the app, so those two files cannot use
  `Motion.swift` (`checkReducedMotion`, `checkDetails`, `.benchNavigation`).
- `docs` is the website served by GitHub Pages. It has one look, the dark
  one, and its pictures of the app are the `-dark` files in `docs/assets`.
  `site.js` draws the burners and runs the terminal's tabs. `demo.js` is the
  live model. What the page prints of the CLI is the CLI's own output on
  made-up machines, reflowed: check it against the code when either changes.

Some internal names predate the name Simmer: the executable is `Monitor`,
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
- The pet's fire takes its color from the load, and it must not flicker
  between colors. `WidgetCore/Flame.swift` holds the choice: smoothing, a
  wider margin to leave a color than to enter it, a settling time and a
  least time between changes. Change a threshold there and in its tests
  together. `Monitor/PetArt.swift` only draws what it is told to burn.
- The app is called Simmer wherever a person reads its name: the window,
  the menu bar, notifications, the widget, the documents and the site. What
  holds saved things keeps the names it had when the app was called Bench:
  `Bench.app`, the `WidgetFramework` data folder, the `Bench/Models` folders
  on drives, the keychain item, the bundle identifier and the types named
  `Bench…`. Renaming one of those moves or loses something a user saved.
- The mark is the fire alone, drawn by `Monitor/Mark.swift` with the pet's
  own code, in the color the pet burns. Only the icon file has a tile under
  it, a light one. There is no dark tile anywhere. The name beside it is
  `Wordmark` in the same file: rounded and heavy, with a small flame for
  the dot of its i, in the same color as the fire.
- Nothing depends on which machine is selected except what is on screen.
  `Connections.fetch(_:)` reads any connected machine and does the same
  with every reading: confirms the runs on it, raises its alerts, keeps its
  history. Ask `fresh(host)` and `reading(host)`, not `available` and
  `snapshot`, whenever the question is about a run or a machine and not
  about the selected page. A failed reading is never evidence that a run
  ended. `Remote.pause(afterFailures:)` spaces out a machine that does not
  answer. Overview shows machines as cards in a grid (`Monitor/Machines.swift`),
  so three and fifteen look the same, or as rows on one sheet with their
  bars in one column. `--check-rows` shows the rows. A machine is words in
  a strict order and two quantities, as segments or as bars. Do not add a
  chart, a gauge or a row of small print to it. A PC with two systems on it
  is one machine. Which system is shown is chosen on that machine's page,
  never in the window's title bar.
- A host that turns up in `~/.ssh/config` is offered, never read: see
  `Connections.lookForMachines`. `--check-found` shows the offer.
- Simmer is a noticeboard for the runs that wait, not a scheduler. It starts
  nothing and writes nothing to a remote machine. `WidgetCore/Capacity.swift`
  holds the plan a waiting run carries and the board: what each GPU has
  free, and for each waiting run in order, the room it would take now or
  what it waits for. A machine that could not be read contributes nothing,
  and two waiting runs are never shown the same room. Change the rules
  there and in their tests together. `Connections.refreshBoard` in
  `Monitor/Workspace.swift` reads only machines the owner connected.
- Keep estimates and confirmed endings apart.
  `WidgetCore/Forecast.swift` holds the pace estimate and the plan for
  notices. `Monitor/RunForecasts.swift` refreshes logs and schedules the
  notices. `Monitor/ExperimentMonitor.swift` reports verified exits.
- `Forecast.estimate` averages the pace over the latest half of the run by
  time, takes one unmatched long gap off the clock first, and never states
  a margin under a quarter of the time left. `Resources/training_log.py`
  supplies the budget, the epoch of each point and the age of the log.
  Backtest a change to the estimate against recorded runs before trusting it.
- The digits of a reading that follows the sampler change at once. Do not
  roll them. A numeric text transition redraws the whole window for most of
  a second, and three such readings refreshed every two seconds cost about
  fifty times what the same page costs without them. `rolling` in
  `Motion.swift` is for values that change about once a minute.
- A length or an arc has inertia: wrap it in `Settled` (`Motion.swift`). It
  starts from nothing when its page comes up, settles on its value with a
  spring, and settles again when the value moves. It takes a change too
  small to see at once, so a reading that twitches at every sample does not
  keep the window drawing. Its cost on a busy page has not been measured
  yet. Measure it before putting it on anything that moves at every sample.
- Use the app's own controls where the system's would bring its blue:
  `BenchMenu` for a menu, `BenchSegments` for a short choice, `BenchSwitch`
  for a switch, `PageTabs` for the parts of a page, `RowButton` for a line
  that can be clicked.
- A page has one main action beside its title, or none. Under the title is
  one row: what narrows the page on the left, lesser actions on the right.
  What is about one machine goes on that machine's page, not in the sidebar.
- One typeface: the system's, at a few sizes. Only the name beside the
  fire is rounded. Figures are semibold with fixed-width digits. Do not
  bring in a rounded, a serif or a monospaced face for part of a page.
- Both appearances are flat, cool and neutral (`Hearth` in
  `Monitor/Style.swift`), with no outlines drawn in ink and no shadows at
  all, and every part of the window is told from the next by its ground:
  the sidebar is the darkest, the bar with the page's title the lightest
  with a line under it, the page between them, and a sheet lies on the page
  with a hairline edge. Corners are `BenchRadius`. Inside a sheet,
  `SheetRule` sets its heading off from what is under it, and a list has a
  row that names its columns. Nothing on a page should read as the first
  line of the thing below it.
- Color is the color of a load. `MachineFires` (`Monitor/Machines.swift`)
  keeps a fire for every machine, chosen by the same `FlameChooser` as the
  pet's so that it does not flap, and a reading, a run's bar and the ring
  are drawn in `FlameFuel.mark`. Do not give a page a fixed accent. Green,
  orange and red are for states, and a state that wants attention carries a
  sign as well, since orange sits close to amber.
- What a page shows has to be understood without the manual. Name a
  control by what it does ("Find runs automatically"), give a column a
  heading, and leave a status out while it has nothing to say.
- A list of things is one line for each, all the same height, with columns
  that line up. What else there is to say about a thing, and what can be
  done with it, opens under its line. Runs, models and folders work this
  way.
- Offer what can be picked instead of asking for it to be typed from
  memory: the processes that are running, the hosts that are configured.
  Going to a thing shows it in its place with its line open. It does not
  lay a sheet over the page that was asked for. What is most often wanted of
  a thing is on the line that first shows it, on whichever page that is.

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
Bench.app/Contents/MacOS/Monitor --check --check-demo --check-forecast --check-pet
```

`--check` starts no polling, sends no notification and leaves the transfer
queue alone. It also ignores the pointer, so a picture does not depend on
where the pointer happens to be. Without `--check-demo` the images show
your own SSH aliases, runs, apps, folders and load, so never share those.

`--check-demo` replaces everything that belongs to the machine with the
stand-ins in `Monitor/Demo.swift`: the SSH host, the runs, the apps and
processes, the model library and its servers, the indexed folders, the
drive, the hour of load and the size of the machine. Each picture is then
read back with on-device text recognition and the check fails with exit
code 12 if it shows the user name, the home folder, a real SSH host, a
tracked run or a W&B account or project of this machine. The message names
the kind of thing and never its value. A page that reads new data from the
machine needs a stand-in there, or the check stops. Recognition can misread
a name, so look at an image before sharing it all the same.
`--four` renders four runs in the dark appearance. `--check-dark` takes
every page in the dark appearance, which is how the site's pictures are made.
`--check-details` opens the first run's details on Overview and one
model's details in the Library. `--check-track` captures the two lists a
thing is picked from: the hosts offered by Add Remote, to
`.build/add-remote.png`, and the processes offered by Track a process, to
`.build/track.png`. `--check-queue` opens a waiting run's line in
Experiments, to `.build/queue.png`. `--check-machine` shows a connected
machine's own page, to `.build/machine.png`. A capture never reads a
machine: `Connections.fetch` returns at once under `--check-demo`.
`--check-appearance` captures the Settings sheet, on its Display pane when
`--check-display` is added. `--check-pet` draws every mood of the pet, and a few
moments of one flame, to `.build/pet-light.png` and `.build/pet-dark.png`.
It also writes `.build/pet-motion.gif`: eleven seconds of the pet being
visited by a scripted pointer, touched and carried, beside another going
through its moods. `.build/pet-fuel.gif` is the fire going through every
color it burns, with the change from each to the next. `.build/pet-play.gif`
is the pet being teased: blown on, stroked, and poked until it turns its
back. All three run the same momentum as the desktop does, but a real drag,
a real click and a real sweep of the pointer still have to be tried on the
desktop, and so does the fire's color under a real load.
Fixtures show layout. They do not prove that real logs can be read.

A copy of the app built somewhere else carries the desktop widget too, and
macOS may register the widget from that copy. Delete `Contents/PlugIns`
from a throwaway copy and sign it again before you launch it.

The system draws the real widget in a process a script cannot capture.
The app's icon is the pet on its chip, drawn by `Tools/Icon.swift` with the
pet's own code, so a change to the pet changes the icon at the next build.
Where it is shown small (the logo inside the app, the icon's own small
sizes, the site) it is the pet's face from close by instead. The site keeps
three drawings in `docs/assets`: `favicon.png`, and for its header the fire
alone with its light, `fire.png`, and the name, `wordmark.png`. Redraw them
with `./build.sh icon`.

`./build.sh widget-preview` draws the widget's own views instead, in both
sizes and every state, to `.build/widget-preview-light.png` and
`.build/widget-preview-dark.png`. The backdrop in those images is a
stand-in for the one the system supplies. How the widget sits on a real
desktop still has to be checked by eye.

For manual checks of the comparison sheet, compare two cached runs, look at
Parameters with the filter on and off, select one metric and then four,
zoom by dragging in both directions, reset, and compare smoothing at zero
and 65 percent. Check Step and Elapsed, both appearances, negative metrics,
sparse series and a run with a single point.

## Changes

Keep a change small enough to review, run `./build.sh test`, and say what
you checked and what you could not. Screenshots in an issue or pull
request should come from `--check-demo`.
