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

The UI tests talk to simvcr on `127.0.0.1:8973`. Use `--port` to change it. `xcodebuild` started by simvcr is told
about the port; in Xcode, set `SIMVCR_PORT` in the scheme's test environment.
