---
description: What simvcr changes in the simulator, and what it leaves alone.
---

# How simvcr works

Every simulator has its own network configuration. simvcr points it to a proxy on your Mac and makes that simulator
trust a certificate authority created on your Mac, in `~/Library/Application Support/simvcr`. Your Mac's own proxy
and trust settings are not touched.

When simvcr ends, even if it is killed, the simulator gets its own proxy setting back. If that ever fails, use
`simvcr reset <simulator ID>`, or restart the simulator. The certificate authority stays trusted in the simulator until
you erase it. Its key never leaves your Mac.

## When the proxy is set

The proxy is set when the first test starts on a simulator, and removed as soon as the test run ends, also if you stop
it in Xcode. Between two tests it refuses every request, so that nothing reaches the wrong recording.

## Tests from the command line

The UI tests talk to simvcr on `127.0.0.1`. When simvcr runs a command, it picks a free port and tells `xcodebuild`
about it, so several runs can share a Mac.

## Tests from Xcode

`simvcr install` puts a copy of simvcr, the launcher, into `~/Library/Application Support/simvcr` and adds a launch
agent. macOS then listens on `127.0.0.1:8973`. When a test connects, macOS starts the launcher, which:

1. asks mise for the simvcr of that project, with `mise which simvcr`, or uses its own copy,
2. starts it on a free port, or uses the one in a terminal if `simvcr record` runs for that project,
3. tells the test the port.

Nothing stays running: simvcr ends 30 seconds after the last test run, and the launcher a minute later. Both write to
`~/Library/Logs/simvcr.log`.
