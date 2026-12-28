# Notes for coding agents

Read [CONTRIBUTING.md](CONTRIBUTING.md) first. It has the build commands,
the layout, the conventions and the interface checks. To drive a running
Simmer from an agent, read [AGENT-USAGE.md](AGENT-USAGE.md).

- Build and test with `./build.sh test` and `./build.sh`. There is no
  Xcode project.
- Work on a copy of the app when the owner has an instance running. A
  rebuild replaces the binary under it, and a restart interrupts transfers.
  Ask before restarting.
- Leave the owner's settings, W&B account, caches, experiment history and
  transfer queue as they are. Tests and `--check` runs must not write to
  them. Do not start a bulk W&B import to test a chart.
- Never print credentials. Never publish an image that was not rendered
  with `--check-demo`.
- An estimate is not an ending. Do not report a run as finished, or stop
  one, because of an ETA.
