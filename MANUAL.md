# Bench manual

Reference for every part of Bench. For what it is and how to build it,
start with the [README](README.md).

Bench is a macOS 13+ SwiftUI desktop panel built with AppKit and a small
C sampler. It builds with Apple Command Line Tools and has no package
dependencies. Log parsing and transfers run `/usr/bin/python3`. Remote
features need Python 3 on the SSH host.

The desktop card starts on This Mac. When connected through WSL, click
Windows for the whole PC or WSL for the Linux environment. For other SSH
machines use the remote tab. Right-click to choose another saved host. The host selection is shared with the dashboard. Returning to This Mac
keeps the remote available in the dashboard. Click outside the tabs to open
the overview or remote details. Drag the card to move it.

On a remote machine the rings show the first GPU and its VRAM usage.
The summary shows CPU and RAM, followed by process memory. Missing readings
show a dash. The widget and dashboard share a single polling loop.
Overview shows CPU, memory, GPU and swap. Select an app in the history
picker to inspect its CPU and memory, including after it exits. Hover to
read a point. Applications groups processes by bundle. Select a row for
history and actions. Processes lists visible tasks by PID. Show App and
Quit App apply to a regular parent application, never an individual helper.
Quit App requires confirmation and sends a normal quit request.

Enable Alerts requests macOS notification permission. The default is off.
Thermal and memory pressure events and sustained CPU use produce local
advice even when banners are off. One notification per episode, with a
15-minute cooldown per category. Click a notification to open Overview.
No automatic termination or cleanup.

The card sits at desktop level, so ordinary windows cover it. Use the ECG
icon in the menu bar to edit settings, recenter the panel or quit. Quitting
saves the position. The local build is ad hoc signed for the machine that
built it. There is no notarized download.

## Customize

On first launch the app creates
`~/Library/Application Support/WidgetFramework/widget.json`.
The repository's [widget.json](widget.json) shows the common keys. Edit the
live file via **Edit Configuration…** and save as plain UTF-8 JSON.
The app checks for changes once a second. Invalid edits display an orange
Config indicator and retain the last valid layout in memory. Save `{}` to
reset. Unknown keys are rejected. Missing keys use defaults.

For example, show a dark two-ring panel without the list or summary.

```json
{
  "theme": "dark",
  "sections": ["rings"],
  "rings": ["cpu", "gpu"],
  "ringColors": ["00BFFF", "FF9955"],
  "scale": 0.9,
  "refreshSeconds": 3
}
```

| Key | Accepted values |
| --- | --- |
| title | Nonempty string |
| theme | system, dark, light |
| palette | Three six-digit RGB hex strings for the accent, local device and remote device |
| scale | 0.75–2, capped to fit the visible screen |
| refreshSeconds | Integer 1–60 |
| remoteHistoryDays | 0–30, default 7. Zero clears saved remote metrics and uses session-only history. |
| historyHours | Integer 0–168, default 24. Setting 0 clears saved history and disables recording |
| cpuAlertPercent | Integer 1–100, default 90 |
| cpuAlertSeconds | Integer 5–3600, default 60 |
| sections | Any nonempty ordered subset of rings, summary, apps |
| rings | One or two distinct metrics from cpu, memory, gpu |
| ringColors | Two six-digit RGB strings without #, in ring order. The original default pair follows the active palette |
| summary | One or two distinct metrics from cpu, memory, gpu, swap |
| appCount | Integer 1–10 |
| overview | Any nonempty ordered subset of runs, machines, history, activity |
| runLine | Any nonempty ordered subset of progress, left, finish, margin, updated |
| widgetRuns | Integer 0–3, default 1. Run lines on the desktop card |
| menuBarRun | true or false, default true. Time left for the next run beside the menu bar icon |

### What is shown

Settings → Display edits the last four keys without touching the file by
hand. Nothing there changes what Bench records.

Overview is a column of blocks: running experiments, the two machines, the
history chart and activity. Tick the ones you want and move them with the
arrows. The page scrolls when they do not all fit. The first block opens
with one sentence: how many runs there are, when the next one finishes,
and whether any is unconfirmed. With nothing running it names the last run
that ended within a day.

Run line picks the parts of a healthy run's line: progress, time left,
expected finish, the margin and the age of the last log reading. A warning
always shows in full. That covers a lost connection, a run past its
estimate and a log that has gone quiet.

The menu bar item shows the time left for the run closest to finishing,
such as 56m. A question mark after it means the run is not confirmed.
Hover for the full line. The desktop card lists up to three runs the same
way.

Command-1 to Command-6 switch pages in sidebar order. Command-comma opens
Settings.

One color means one state everywhere. The accent color is a run Bench can
see running. Orange is a run nothing confirms right now. Yellow is a run
past its estimate. Gray has no estimate. A healthy run carries no badge.

### Two widgets

The floating card is drawn by Bench and refreshes every few seconds. It is
the place for live hardware.

The desktop widget is a system widget for macOS 14 and later. Right-click
the desktop, choose Edit Widgets and search for Bench. The small size
shows the run closest to finishing. The medium size lists up to three. It
shows runs only, because the system redraws widgets on its own schedule.

Bench writes what the widget shows to
`~/Library/Application Support/WidgetFramework/Widget/status.json`, at
least once a minute, and asks for a redraw when a run appears or ends,
contact is lost or regained, or an estimate moves by more than two
minutes. In between, the widget counts down by itself. The widget is
sandboxed and can read that one folder and nothing else. When the file is
more than ten minutes old, Bench is not running or the Mac was asleep, and
every run is shown as unconfirmed.

## Data

- CPU uses busy ticks divided by total ticks since the previous reading.
  The first reading shows a dash. Memory estimates used RAM from internal
  pages minus purgeable pages plus wired and compressed pages.
- GPU uses the highest available IOAccelerator device utilization.
  This driver counter varies by hardware and OS. Swap shows used bytes in
  decimal GB. Unavailable readings show a dash.
- Top Processes sums readable physical footprints by outermost .app path.
  This includes nested helpers but excludes daemons and helpers outside
  that bundle. Values can differ from Activity Monitor.
- Normal, Warm, Hot and Critical reflect macOS thermal state.

- History starts at launch, sampling roughly once per minute while running.
  Hourly JSON files in the History folder beside widget.json store system
  readings and CPU and memory by app filename, without arguments or full
  paths. Same-named bundles share a history series. Only the configured
  window is loaded. Expired hours are pruned in whole files. No cloud sync.
- Process and app CPU use one core as 100%. System CPU is normalized
  across all cores. New processes need two samples. Unreadable values
  appear as a dash. Process details are sampled on demand.

## Development

Sources/WidgetCore defines the configuration, DataSource protocol and
Snapshot model. SystemSampler queries Sources/Metrics on a serial queue.
History requests all metrics even when hidden. Add metrics in
Config.swift and Sampler.swift, and layout sections in Card.swift.
The app shell in main.swift owns the window, scheduling and reload logic.

Run `"Bench.app/Contents/MacOS/Monitor" --check` from this
directory after building. It briefly displays both themes, saves panel
and dashboard renders with real app and process names to .build, and checks layout changes and
invalid configuration recovery using a temporary file. The renders exclude
the live wallpaper behind the panel.

## Motion

Opening the dashboard on the same display expands a temporary copy of
the widget into the window frame over 340 ms. Metric tiles enter 60 ms
apart. Charts reveal from left to right on navigation or range changes.
Sampling updates the existing content without replaying the entrance.
Numeric transitions use macOS 14 or later. Reduce Motion skips these effects.
Run the check with both `--check --check-reduced` to exercise the fallback
without changing system preferences.

## Resources

Open Experiments in the sidebar to track local jobs or inspect agent reports.
Select a PID in Processes and choose Track Run to prefill it. Local process
usage is sampled while the dashboard is active. Reported progress is
provided by the submitting agent. Only explicitly tracked jobs are listed.

Models checks loopback every 30 seconds while the page is open.
Port 11434 uses /api/ps. Other ports use /v1/models. Redirects are disabled.
The cached list reads Ollama manifests and Hugging Face directory names.
No weights are loaded.

Storage scans common model caches and tracked output folders on demand.
Add Folder to include a project. Keep excludes a path from review.
Shared blobs and unfinished run directories are excluded automatically.
Run records and settings live under ~/Library/Application Support/WidgetFramework/Resources.
See [agent usage](AGENT-USAGE.md) for the bundled JSON CLI and examples.

## Experiment history and alerts

Open Experiments → History for a tracked run. Hover over a plot to compare
GPU, VRAM, CPU and RAM on one time axis. Filters cover the last 15 minutes,
hour or day of the recorded run, or its full duration. A gap or dash means
no process reading was available. Windows uses the busiest engine and
local GPU memory. Linux uses NVIDIA SM and per-process memory when reported.
The Mac sampler exposes process CPU and memory. Local and Linux CPU percentages
use one core as 100%. No whole-device fallback is used.

While Bench is running, a tracked experiment on the selected host keeps
monitoring active even with the dashboard closed. Disconnect stops SSH.
Remote samples normally arrive every 15 seconds. Local samples are stored
roughly every 10 seconds or at the configured interval if slower. Turning
off the corresponding device history stops automatic archival of new samples.
Run data lives in Resources/RunHistory/experiments.sqlite under the app support
directory. It survives termination and is independent of device retention.
Use Clear history in the sheet to remove a single run’s samples.

Use Enable alerts in Experiments and allow macOS notifications. Clicking an
experiment notification opens its history. Completion and failure are
reported by the experiment or its launcher. Two confirmed missing process
samples generate an exit notice without inferring success. Failed connections
and unavailable counters are not evidence of process exit. Lifecycle state
persists across launches to avoid repeat notifications.

### Expected finish

Overview and the widget summarize progress. The widget picks the nearest
expected finish across tracked runs. In Experiments, click the estimate for
its basis, last reading and pace variation. A step or epoch budget and two
timed progress readings give an ETA. Bench can also use the percentage
reported by a launcher. Early stopping, evaluation and stalled logs may
change the result. A full progress bar alone never confirms success.

The pace is the average over the latest half of the run, so a slowdown
moves the estimate. One long pause with no match elsewhere in the run is
left out as a one-off. Evaluation or checkpoint time that recurs is
counted. The range shown with the basis is never narrower than a quarter
of the time left. A running experiment shows at most 99%. An estimate
that has passed says so instead of counting below zero.

With alerts enabled, Bench schedules local Mac reminders about ten minutes
before the ETA for runs expected to take at least 30 minutes. It also
schedules an unconfirmed reminder three minutes after the estimate. A
process still seen running pushes that reminder back. Scheduled reminders
can fire after SSH disconnects or Bench quits. Sound and delivery depend
on macOS notification settings and Focus. There is no phone relay.

Reconnect to the tracked host with Bench open for updated readings. A new
ETA replaces pending reminders. After an unconfirmed reminder, a fresh
future ETA for a process seen running triggers a correction. A confirmed
exit cancels pending reminders. Turning alerts off cancels them too.

### Compare experiments

In Experiments, select two to four runs and click Compare. Rows and line
colors follow selection order. Compare the first 15 minutes, first hour
or full runs. Hover for synchronized readings at the same elapsed time.
The summary always covers the full saved series.

New runs record process start (remote start estimated from reported uptime)
or the first running report and the reported finish time. Late tracking leaves
an empty interval before the first measurement. With missing timestamps,
≈ uses the first or last recorded measurement as the corresponding endpoint.
The elapsed interval includes pauses. CPU and GPU averages use trapezoidal
time weighting and exclude missing endpoints and gaps of 38 seconds or more.
A single sample can establish a peak, but not a time average. Hover over
Avg GPU values to inspect the covered duration. Different operating systems
can report different CPU and GPU metrics. For direct performance comparisons,
prefer runs measured by the same provider on equivalent hardware.

### Training comparison controls

Parameters opens a searchable table. Differences only starts enabled for
multiple runs. A missing value counts as a difference. Metrics lets you
choose multiple plots or restore the defaults. Drag across a chart to zoom
all plots together. Double-click or use Reset zoom to return to the full
range. Smooth adjusts the weight of the previous exponential average,
from Off to 95%. This affects lines only. Hover values and summary
statistics use recorded measurements. Switching between Step and Elapsed
resets zoom. Switching the split restores default metrics.

The range beside each plot title covers the recorded values in view.
It shows a dash when the zoom holds no logged point. A line still runs
to the plot edges when its neighboring points lie outside the zoom.

### Training logs and step alignment

Use Experiments → Import logs to add past runs without a PID. For an existing
run, open Training and use the link button to select a file or output folder.
A tracked local output folder is discovered automatically. For remote logs,
choose the saved SSH host and enter an absolute Linux or Windows drive path.
Windows paths such as `D:\runs\trial` are translated to WSL mount paths.
Open Compare → Training to compare 2–4 runs. Training and validation use
separate loss and accuracy fields. The learning rate plot shows the schedule.
The parameter summary uses the configured rate or the first logged value.

The Training view re-reads logs every 30 seconds while open. It keeps the
last parsed values and source path in Resources/TrainingLogs. Only parsed
fields return over SSH. A failed refresh displays a warning and retains
cached values. Reconnect to the selected machine for remote updates.

Choose one run per directory. Recognized files include trainer_state.json,
metrics.jsonl, train.jsonl, metrics.csv, results.csv, train.log and the most
recent numbered checkpoint's trainer_state.json. Select the file directly
to resolve multiple logs. Sibling training_args.json, config.json or flat
hparams.yaml can supply parameters. Limits are 16 MiB per log and 100,000
distinct steps. Checkpoints are never loaded.

### Automatic training log discovery

Experiments → Auto-discover is on by default. About every 45 seconds,
Bench checks local Python and training runtimes and the current SSH host
when that host is polling. It uses the sampled process list (up to 64
candidates per scan). Windows requires WSL interop and an absolute output
or log directory in the command line, such as --log_dir "D:\\runs\\trial".
On Mac and Linux, Bench also checks open log writers and conventional
runs, lightning_logs and wandb subfolders of the working directory.
A matching W&B metadata program can identify custom script names.
Discovery checks at most two levels below each root, skips symlinks
and ignores stale directory matches. A live writer takes priority.
The scanner checks launch arguments on the source machine. It returns
candidate indexes and paths, never full commands or environment variables.

Only a unique match with readable stepped metrics gets registered.
A shared path, multiple files or unreadable metrics may require Track Run
and a manual log link. Automatic refresh respects existing links.
Turning discovery off stops new scans and leaves tracked runs intact.
Very short jobs may finish between scans. Log rotation may require relinking.

Select events.out.tfevents* for TensorBoard simple values and scalar
tensors, run-*.wandb for W&B history and configuration, or an exported
wandb-history.jsonl. A single-file run folder also works. W&B files/config.yaml
can supply parameters. Local readers work without W&B cloud access or SDK installs.
Readers validate binary checksums and defer partial trailing records.
Only recognized metric names are graphed. Custom tags, media and histograms are outside the reader's scope.

### W&B Cloud

Open Experiments → W&B Cloud. Bench checks the local W&B Cloud login
when you open the sheet. It can use WANDB_API_KEY inherited by the app
for the cloud host or the exact api.wandb.ai record written by wandb
login in NETRC, ~/.netrc or ~/_netrc. A Finder launch may not inherit
your shell environment. Disconnect disables automatic reuse. Choose
Check this Mac to reconnect explicitly.

Open W&B in browser opens the official authorize page. Web sign-in alone
does not grant Bench API access. For five minutes while the sheet is open,
Bench checks for a changed CLI login file. On verification it brings Bench
forward. You can also drop a W&B API key as text or use the secure field.
Stop checking or close the sheet to end the wait. Bench does not read
browser cookies or monitor the clipboard. The verified key is stored in
macOS Keychain. Disconnect leaves W&B CLI files untouched.

Check both looks for a login on the selected SSH host: the WSL SSH user
and the Windows user exposed by WSL interop. Bench remembers a host you
have checked this way and checks it again whenever W&B Cloud opens with
that host selected. If this Mac has no login and only one remote login
verifies, Bench selects it. Otherwise choose Use login. After
disconnecting, use Check both to check again.

Remote queries use Python on the SSH host. Windows lookup uses the
PowerShell user's profile, standard W&B login files and visible environment
settings on that same machine. The key stays on the remote computer.
Bench stores the selected SSH alias, OS and W&B account name on this Mac.
Each remote data request checks the account again before reading the
project. A changed account requires reconnecting. Live sync needs SSH
access to the saved host. Disconnect in Bench leaves remote logins intact.

Bench lists the default entity, personal
workspace and teams returned by W&B, then reads their projects in pages.
Search by team or project and select individual projects or all visible
matches in a team. Use Add a project by path for a shared project missing
from the list. Refresh reloads the catalog. Existing project selections
are preserved even if a team is temporarily unavailable.

Sync selected reads all run pages for the selected projects. The first
quarter of the progress bar tracks the project list. The rest tracks
the per-run offline downloads. The status shows the current project, its
run count when available and the cumulative number of unique runs.
Done closes the window while work continues. Stop takes effect between
runs. Each finished history is saved atomically. The index changes only
after all selected histories have been processed.
Successful sync replaces the cloud list with the selected projects and
saves the selection. The first successful sync enables 15-minute refresh
while Bench is open. Disable the toggle for manual sync. Disconnect
removes the Keychain entry and stops new syncs, keeping local snapshots.

Bench saves W&B histories on this Mac in
~/Library/Application Support/WidgetFramework/Resources/Wandb. It reads
step ranges in pages of 1,500, up to 100,000 distinct steps per run.
The cache contains recognized training data, up to 256 filtered scalar
parameters and up to 128 numeric metric names per page. Media, private
credential fields and model files are excluded. Training and Compare
read the cache without contacting W&B. Use Parameters for the saved
configuration and the lower metric selector for custom charts.
Unchanged completed runs are reused across refreshes.

For an initial offline download with no account connected, launch Bench
with --connect SSH_ALIAS --cache-wandb-projects N. This uses the WSL
login, checks the number of visible projects before selecting them all
and remembers their paths. Only use it when every visible project is
intended. A pending download survives relaunches and retries every minute
while Bench runs. Cancel it in Experiments → W&B Cloud.

The list groups exact entity/project/run_id matches without rewriting
individual process histories. The reader uses W&B RunRecord fields or
explicit wandb_entity, wandb_project and wandb_run_id in sibling config.
Reopen Training once for older links to re-read identity metadata. For
missing metadata, use the link icon beside a local or remote run and
search by cloud path or display name. Unlink suppresses automatic
matching until Use automatic match is selected. The original IDs and
machine-specific history files remain separate on disk.

Rows require a nonnegative numeric step, global_step or iteration. Repeated
steps merge fields, with the latest valid value winning. Accuracy fractions
are converted to percentages. Values above 1 or ending in % use percent units.
Step alignment uses the actual logged step. Hover snaps to a logged value
and leaves other series blank if that step is absent. Elapsed alignment
needs elapsed_seconds or timestamps (relative to the first timestamp).
Elapsed times rarely match across runs, so each run shows its closest
logged value within one typical logging interval. It stays blank across
longer pauses and past its last point.
Device resource history retains its own time axis.

## Machines

Select a connected machine to see the CPU, logical CPU count, system,
GPU, driver and memory. For WSL connections, the overview, remote detail and desktop
widget share a Windows / WSL switch. Windows is selected on first successful
host detection. Bench remembers the choice per SSH alias. During monitoring,
both scopes are sampled every 15 seconds and saved separately. Older samples
stay in WSL. Only metric values are archived, never process lists.

Windows requires WSL interop and Windows PowerShell on /mnt/c. A fixed
read-only CIM query retrieves system CPU, OS-visible memory, system drive
capacity and process counters. The host RAM label sums installed modules.
Process RAM is working set (shared pages can appear in multiple processes).
Process CPU is normalized across logical CPUs. Select GPU only to filter for processes with observed GPU activity or
memory. The GPU column shows the busiest engine over a short interval.
Local VRAM is the Windows local segment counter. Allocated shows dedicated
allocations. These can overlap, include shared resources and differ from
the device total sampled by NVIDIA. Virtualized workloads can appear under
a VM worker. Check WSL for individual Linux jobs. Missing counters or
ambiguous DXGI adapter matches are shown as unavailable.

Track binds a Windows experiment to the host, PID and creation timestamp.
The process menu requests confirmation before changing CPU priority or
requesting window closure. The connection must be able to verify the same
process, owner and interactive session. End experiment stops one tracked
Python, TorchRun, Julia or Rscript process immediately and can lose unsaved
work. It does not stop a whole process tree. No action runs automatically.
A failed Windows
query leaves a gap without relabeling Linux readings as Windows.
No WSL settings are changed.

The sidebar separates the overview, detailed This Mac history, experiments,
models, storage, apps, processes and SSH hosts. Machine selectors list saved hosts only. Use Add Remote to search for an
existing literal SSH alias. The CLI hosts command still lists configured aliases. The last selection is remembered. Disconnect
stops polling. One selected machine refreshes every 15 seconds while the
dashboard is visible or the widget displays that remote. Use Events to opt into background monitoring for the selected host for this session. 
Overview → Device history compares this Mac (solid line) with the selected
SSH machine (dashed line). Choose memory, CPU, GPU or remote VRAM and hover
to compare readings. Memory is a percentage of each device’s own RAM.
GPU and VRAM use the first reported remote GPU. Both scopes show whole-device GPU metrics. Gaps in coverage remain blank. Remote metrics use
local receipt times. Bench stores the SSH alias, timestamp and four utilization
percentages in `~/Library/Application Support/WidgetFramework/RemoteHistory/metrics.sqlite`.
It does not save remote process lists. Each reading commits independently.
History is available while offline. Periods without monitoring stay blank.

Settings → Remote history controls retention across all SSH aliases. Choose
Session only, 1, 3, 7, 14 or 30 days. The default is 7 days. Apply confirms
shorter retention before clearing expired records. Session only clears the
database and keeps up to 7 days in memory until quit. Changing the setting
in widget.json applies directly. Bench prunes on startup, on changes and
hourly while running. Reusing an SSH alias for another computer also reuses
its history. Choose 30d in Overview for longer comparisons.
Local history follows historyHours. A wider chart range does not extend retention.

Open Settings (Command–comma) to choose a mode, switch between Mist, Ocean,
Pine and Iris, or edit individual colors. Apply writes theme, palette and remoteHistoryDays
to widget.json. The widget uses the same mode and the same palette. Custom ringColors override the local rings.
Bench adjusts palette contrast by appearance. Task states keep consistent
icons, text and colors across palettes. Bars in task lists compare each
value with the largest visible value in its column. CPU at 100% uses one core.

See [remote requirements](AGENT-USAGE.md#remote-machines). To select a host
at launch, pass `--connect SSH_ALIAS`. With `--check`, this also captures
the remote page without changing the saved host.

## Model library and transfers

Models → Library groups Ollama manifests and Hugging Face snapshots by
name-derived family. Status is a local metadata check. Cached means weight
files are present. It does not verify file contents or run a model.
The library counts allocated bytes of resolved cache paths. Paths referenced
by more than one entry are counted once under Shared. Unreferenced files,
partial downloads and other supporting caches can make the Storage total larger.

Models and Storage share a machine picker. Select This Mac or a known SSH alias.
Switching machines keeps Library or Transfers selected. The transfer filter
can show all machines or just the selected machine. Servers is local only,
so switching to a remote host from Servers opens Library instead.
Use `--models --connect SSH_ALIAS --remote-library` to open a remote library.
Remote Storage lists capacity per drive and indexes selected cache, models and
experiment directories. The index is bounded and does not cover the whole disk.
Metadata-only entries have no detected weights. Copy Path uses the remote path.

Choose Download or select a remote drive and use Download here. Bench retrieves
public Hugging Face files directly on Linux or WSL via Python 3.9+ over SSH.
No credentials are forwarded by the downloader. Choose a writable drive and
confirm the destination under `Bench/Models`. Downloads pin the commit, check
available space and verify file sizes and available LFS checksums. Completed
files remain on cancellation. Existing files of the expected size are skipped.
Downloads do not launch inference or change services.

On this Mac, the home Hugging Face cache is `~/.cache/huggingface/hub`.
External volumes use `Bench/.cache/huggingface/hub`. Ollama controls its own storage.
Download opens a confirmation sheet for a local Ollama tag or Hugging Face
repository. Use a relative filename to limit the transfer. A missing snapshot
shard offers Repair from its row menu using the original commit. Ollama needs
its local service running. Bench uses the Python environment of the installed hf launcher when available,
with HTTP mode and the existing Hugging Face cache. Live speed control needs a Python-based hf launcher. Ollama pulls use the streaming API on 127.0.0.1:11434.
The server controls reuse of its cached layers. A public remote Hugging Face download records
its commit and partial files in the selected cache under .bench-downloads.
Bench requests the remaining range and verifies the returned Content-Range,
file size and any supplied LFS checksum before publishing. A server that
ignores the range causes a safe stop. Cancellation may leave partial files.

Storage reports the selected local drive's capacity separately from the
indexed folders across all drives. Use Add Folder for project or external
disk folders and Reveal to inspect them. Keep protects an item from the
review filter. Bench does not automatically remove files.

## Transfers and events

Use Copy or move in the model row menu. Bench copies the whole repository
or standalone model folder, including hidden files. Check the contents and
trust the source and destination before confirming. Ollama shared layers,
incomplete entries and metadata-only entries are excluded. Copying files
does not convert a model to a different runtime or precision.

Cross-machine copies use SSH between this Mac and one Linux machine.
On one machine you can copy or explicitly move between distinct disks.
A move removes source files after verification. Stop active writers first.
Bench needs Python 3.9+ on both ends and a destination supporting exclusive
rename. Existing destinations are never merged. Temporary files are staged
on the target and read back for SHA-256 verification. If interrupted after
publication, inspect both folders before retrying.

Pending jobs are saved atomically in
`~/Library/Application Support/WidgetFramework/Resources/Transfers/queue.json`.
The queue contains paths, SSH aliases and job metadata. It excludes provider
logs, tokens and SSH keys. Opening Bench restores queued and interrupted
copies and downloads, including after a reboot. No login item is installed.
Cancelled or completed jobs stay out of the queue. An interrupted move
requires Review before restarting, because it can remove source files.

Open Models → Transfers → Limits to set the maximum number of active jobs
across all machines (1–8, default 1). Downloads and file transfers each have
an additional concurrency ceiling and a default per-task rate in decimal MB/s.
Click the task title or chevron and use Speed limit to override its category default or
return to that default. Zero means unlimited at that level. All managed tasks
share the total limit, including local copies and remote downloads.
Changes apply to running workers through a control pipe without restarting.
The scheduler splits available bandwidth equally up to each ceiling, then
redistributes unused capacity. With a 20 MB/s total and one of two jobs capped
at 4 MB/s, the other can use 16 MB/s. Recent throughput feeds a periodic
adjustment so slower tasks can release capacity and reclaim it when needed.
Rate caps apply to model payload bytes. Expect short buffering fluctuations
and additional protocol traffic. The allocation is a budget, not measured
speed. The queue persists both shared settings and individual overrides.
Lower concurrency lets existing jobs finish. The scheduler
skips tasks whose type is saturated or whose destination is already in use.

Hugging Face rate limiting requires a Python hf installation with the requests
backend on this Mac. Bench paces remote public downloads, SSH senders and
disk copies directly. Ollama manages network traffic in its own service and
is excluded from speed limits. Its tasks count toward the concurrency limit.

Drag a task to the top or click its up arrow to give one task priority
across all machines. Click the highlighted arrow to restore equal sharing.
A boosted transfer initially gets 70% of the shared limit. The rest is
shared equally, with unused capacity redistributed subject to each cap.
Without a total limit, Bench estimates the pool from recent concurrent
throughput after warm-up and leaves the boosted task at its own ceiling.
The displayed speed is measured. Expand the row for its current allocation.

Changing priority among running workers updates their budgets in place.
When a slot is required, Bench can interrupt a resumable download or copy
and automatically requeue it. Moves, finalization and Ollama workers keep
their slots. Paused tasks stay paused. Priority and order survive restart.
Pause All and Resume All affect all machines. Queue settings, order and
manual pauses are restored on launch.

Use Pause on an active, queued or reconnecting job. Pausing closes the active
transfer and keeps its partial files while other jobs run. Resume requeues it.
Manual pauses persist across restarts. A move that needs confirmation stays
in Review move. Final verification and source removal cannot be paused.
Ollama may continue a shared pull independently of Bench.

The progress line shows bytes present including cached data. The rate uses
recent byte differences and excludes data already present when resuming.
ETA covers the remaining transfer, excluding verification. Speed and ETA
stay blank until enough samples arrive and expire after five idle seconds.
Ollama reports the current layer, with the rate reset at layer boundaries.
Bench shows step progress when byte totals are unavailable.

After a network interruption, Transfers shows Waiting for connection. Bench retries after 5, 10, 20, 40
and then 60 seconds between attempts. Other queued work can run meanwhile.
Use Retry now to reconnect early. Cancel or explicitly disconnect the peer
to stop automatic retries. A new copy with the
same source and destination can reuse the hidden `.bench-resume-*` folder
left on the destination. This folder takes disk space until completion.

Each reconnect checks source metadata and the SHA-256 of saved prefixes.
Only remaining bytes and verification data travel over SSH. A changed
source, failed integrity check, conflicting target or host key error stops
the transfer for review. No destructive move is automatically replayed.
Copies between two drives can also reuse saved prefixes.

The open Models and Storage pages refresh every 30 seconds. The selected
SSH host is checked about every 15 seconds while monitoring. The Events
popover keeps up to 100 events in memory. Alerts cover failed checks and
recovery, transfers, free space below 5 GB, and three consecutive readings
above 95% RAM or at least 85 °C GPU temperature. Notifications use the bell
setting with a two-minute cooldown per identical message. An SSH check
failure can also indicate authentication or collector errors.
