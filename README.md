# Simmer

**Know when a training run will finish, and get told when it does.**

Simmer is a native macOS app for people who train models on a GPU box they
reach over SSH. Each run gets one line: how far along it is, how long is
left, when it should finish, and whether anything has confirmed that. The
reminders still arrive when the connection drops.

![Overview: one run going, the time to the next finish, two runs waiting for a machine, and a schedule with a lane for each machine](docs/assets/overview.png)

Simmer, 小火 in Chinese, is what keeping a pot on a low fire is called: you
do not stand over it, and you are told when it is done. It was called Bench
until December 2026. The app's file, its data folder and this repository
still carry the old name, so nothing a user has saved moves.

[Website and live demo](https://tianyi-zhang-02.github.io/simmer/) ·
[Manual](MANUAL.md) · [For coding agents](AGENT-USAGE.md) ·
[Contributing](CONTRIBUTING.md)

## Why

Experiment trackers record everything and say little at a glance. You
leave a job on a server and nothing tells you when it ends or dies. Simmer
is built the other way round.

- **One line per run.** Progress, time left and expected finish. Click it
  for what the estimate rests on.
- **Alerts that survive a dropped link.** macOS holds the reminders, so
  they fire without SSH and with Simmer closed. They say what is confirmed
  and what is only expected.
- **Hardware next to training.** GPU, VRAM, CPU and memory of the process,
  beside its loss curves.
- **Agents welcome.** `monitorctl` gives a coding agent the same state as
  JSON. A person still makes the call.
- **Room for the next run.** Agents register what they are about to run,
  and one board says which GPU has room now and what each waiting run is
  waiting for. Simmer starts nothing itself.

## What is in it

- A floating desktop pet, a small flame that grows as the nearest run gets
  on, which opens into a card of live gauges.
- A dashboard for this Mac and one SSH host at a time, including a Windows
  PC reached through WSL.
- A system desktop widget, on macOS 14 and later, with the time left for
  your runs.
- Experiments: finds training processes and their TensorBoard, W&B, JSONL
  or CSV logs, follows each process by PID and start time, estimates the
  finish, and reports the exit.
- Compare two to four runs: resource use, training curves on a shared
  zoom, smoothing, and the parameters that differ.
- A local cache of W&B projects for offline reading.
- A model library and storage view for both machines, and a transfer queue
  with rate limits.
- Your choice of what to see: which blocks Overview shows and in what
  order, which parts make up a run's line, and whether the next finish
  sits in the menu bar.

| | |
| --- | --- |
| ![The Experiments page with three running experiments](docs/assets/experiments.png) | ![Comparing three runs](docs/assets/compare-light.png) |

## Requirements

- macOS 13 or later and Apple Command Line Tools. The build targets the
  architecture of the Mac it runs on.
- `/usr/bin/python3`, which comes with the Command Line Tools, for reading
  logs and moving files.
- Optional remote host: Linux or WSL with Python 3, listed as a `Host` in
  `~/.ssh/config`, with key authentication and a known host key.
  `nvidia-smi` supplies GPU readings.
- Optional model downloads: the `hf` command or Ollama.

## Build and run

```sh
./build.sh test
./build.sh
open Bench.app
```

There is no notarized download. The build is signed ad hoc for the Mac
that built it.

## See it without a GPU box

The app can draw itself from fixtures and save the images to `.build`.

```sh
Bench.app/Contents/MacOS/Monitor --check --check-demo --check-forecast
```

This starts no polling and sends no notification. The
[website](https://tianyi-zhang-02.github.io/simmer/) has a demo you can
drive: let a run finish, pause it for evaluation, or cut the connection.

## Finish estimates

An estimate needs a budget and a pace. The budget is the step or epoch
count the run states in its log or config. The pace is the average over
the latest half of the run. One long pause with no match elsewhere is left
out, while evaluation that recurs is counted. A launcher can also report a
percentage with `monitorctl report`.

With alerts on, Simmer hands macOS two reminders for each run.

1. Ten minutes before the expected finish, for runs longer than half an
   hour.
2. Three minutes after it, if nothing has confirmed the ending. This one
   says "should be finished · not confirmed" and gives the time of the
   last update.

A run still seen running pushes the second reminder back. A run found
still going after that reminder fired gets a correction. A confirmed exit
cancels both and reports how long the run took.

On nine recorded runs, an estimate made a quarter of the way through
missed the finish by a median of 6% of the run's length. At half way it
was 5%, and at three quarters 3%. The worst miss was 14%. A run that stops
early cannot be predicted, so an estimate is never shown as a result.

## Privacy

- Simmer has no server of its own and sends no telemetry. It talks to your
  SSH host, and to W&B, Hugging Face or Ollama only when you use those
  features.
- Simmer reads `Host` names from `~/.ssh/config`. Over SSH it runs a
  read-only Python collector from standard input and installs nothing.
- A W&B key you enter is stored in the macOS Keychain. Simmer can also
  find an existing W&B login on this Mac, or use one on the SSH host. A
  remote key stays on that host.
- Images written by `--check` show your own apps and hosts unless you add
  `--check-demo`.

## Status

Version 0.5. Early.

- Alerts reach this Mac only. There is no phone relay.
- Only the selected SSH host is polled.
- A log with no stated budget gets no estimate.
- Some internal names predate the name Simmer. See
  [CONTRIBUTING.md](CONTRIBUTING.md).

## License

[MIT](LICENSE). Simmer is not affiliated with Weights & Biases, Hugging
Face, Ollama or NVIDIA.
