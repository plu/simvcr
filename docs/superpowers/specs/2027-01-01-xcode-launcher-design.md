# Running tests from Xcode: design

Status: approved 2027-01-01. Changes the "Commands" and "How tests call simvcr" parts of
[the simvcr design](2026-12-31-simvcr-design.md).

## Intent

Cmd+U in Xcode just works. Developers turn recording on and off easily, for example to record one test. Users of
simvcr never have to edit a scheme. Several runs can share a Mac.

## Goals

- After `simvcr install`, once per Mac, Cmd+U and the test diamonds replay with nothing else running.
- `simvcr record` in a terminal turns recording on for the project in that folder until Ctrl-C.
- Only the tests say where the recordings are. There is no `--dir`, so the two cannot disagree.
- When mise updates simvcr, or a branch selects another version, the next test run uses that version.
- `simvcr record|replay -- <command>` needs no installation, and several can run at once.

## Non-goals

- A menu bar app. It could use the launcher later.
- Starting simvcr for tests on another Mac or on a device.

## Anti-goals

- Scheme pre- and post-actions, or scheme variables.
- A recording mode that stays on unnoticed, or that is committed by accident.
- Replay that uses the network. Without a recording switch, Cmd+U only ever replays.

## Approaches

Starting simvcr:

1. **launchd starts a launcher on demand (chosen).** One installation per Mac, nothing to remember.
2. simvcr stays open in a terminal. Least work, but Cmd+U fails whenever it was forgotten.
3. A menu bar app. A clickable switch, but the most to build and ship.
4. Scheme actions, as on `feat/free-control-port`. Rejected: a burden on every user.
5. The test helper starts simvcr itself. Tried: the program starts, but `simctl` cannot reach its service.

Choosing the version:

1. **The launcher asks `mise which simvcr` in the project (chosen).** Updates and branches need no action.
2. mise's `postinstall` runs `simvcr install`. The last installed version would apply to every project.

Turning recording on:

1. **`simvcr record` in a terminal (chosen).** Ends with Ctrl-C and concerns one project.
2. `record: true` in the test. Easy to commit by accident.
3. A variable in the scheme. Edits the scheme again.

## Parts

### Launcher

`simvcr install` copies the running simvcr to `~/Library/Application Support/simvcr/bin/simvcr`, writes a launch agent
to `~/Library/LaunchAgents`, and loads it. Running it again replaces both. `simvcr uninstall` removes them.

The agent runs that copy with a hidden `launcher` subcommand, so there is no second executable to build. launchd
listens on `127.0.0.1:8973` and hands the socket over with the first connection. The launcher:

1. Gets the folder of the test's source file from the test.
2. If a simvcr in a terminal is registered for a project that contains it, answers with its port.
3. Otherwise runs `mise which simvcr` in the source folder. `install` stores where mise is. If that fails, it uses
   its own copy.
4. Starts that simvcr in replay mode on a free port, or reuses the one it started from the same file, and answers with
   the port.

Folders are compared as absolute paths with symbolic links resolved. The started simvcr ends when its connection to
the launcher closes, so a crashed launcher leaves nothing behind. The launcher quits after 60 seconds without any
simvcr. It must not quit sooner than 10 seconds after it started: launchd delays the next start until then (measured).

The launcher and the simvcr it starts log to `~/Library/Logs/simvcr.log`.

### End of a test run

The proxy is set when the first test starts on a simulator, and stays set between the tests of a run, when it refuses
every request. The helper sends the process ID of the test runner, which is an ordinary process of the Mac. When the runner ends,
simvcr discards its open test and removes the proxy from its simulator. This also covers tests that are stopped in
Xcode. A simvcr that the launcher started quits 30 seconds after its last runner ended.

### Terminal

- `record` and `replay` without a command register with the launcher for a project until Ctrl-C: the Git repository that
  contains the current folder, or the current folder if there is none. `replay` is for `--strict` and
  `--record-missing`. Without the launcher they fail and name `simvcr install`.
- They refuse to start while tests of that project run with another simvcr.
- `--dir` is refused with a message that names `SimVCR.start(for:recordings:)`.
- With a command, they pick a free port, pass it on as `TEST_RUNNER_SIMVCR_PORT`, and never talk to the launcher.
- `--port` still sets a fixed port. It bypasses the launcher, and the tests then need `SIMVCR_PORT`.

### Test helper

    SimVCR.start(for: self)
    SimVCR.start(for: self, separateBy: [.device, .iOSVersion])
    SimVCR.start(for: self, recordings: "/path/to/Recordings")

- `recordings` is the recordings folder, relative to the file that calls `start` or absolute. The default is
  `Recordings` next to that file. The path is fixed when the tests are built, so tests that are built in one place and
  run in another must pass it. Each test sends it to simvcr, which reads `simvcr.json` there at the start of the test.
- `separateBy` keeps recordings apart in a folder inside it: `iphone` or `ipad` for `.device`, `ios26` for
  `.iOSVersion`, `ipad-ios26` for both. Only the major version counts, so a minor update keeps the recordings. The
  default is one shared recording, because headers such as `User-Agent` are not compared. `simvcr.json` stays at the
  top. There is no fallback to another folder: it could hide real differences, and it would be unclear which file a
  new recording replaces.
- With `SIMVCR_PORT` the helper talks to that simvcr. Otherwise it asks the launcher, once per runner process, so a
  test run either records or replays as a whole.
- Failures say what to do: run `simvcr install`, or `simvcr record` if a test has no recording. If
  the folder is missing, they name it and `recordings:`.

### Versions that do not fit

Requests carry the number of the protocol, which only changes when the protocol does. If it does not fit, the test
fails and says which of `SimVCRTesting`, simvcr and the launcher to update. A helper from before this change gets
such an answer from the launcher too.

### Safety

- The launcher and the control server accept only `Content-Type: application/json` and a `Host` of `127.0.0.1`, so
  that no web page can use them.
- The launcher only starts a program that mise names, or its own copy, never a path from the request.
- Creating the certificate authority takes a file lock. Today, two first runs at once can mix up key and certificate.

## From `feat/free-control-port`

Kept: free ports. `separateBy` replaces the free-form `folder`. Dropped: `--background`, `--idle-timeout`,
`simvcr stop`, the pid file, `/v1/status` and the scheme instructions.

## Limits

- macOS announces the launch agent as a background item when it is installed.
- macOS may ask for permission if the project is in Documents, Desktop or Downloads, because launchd starts simvcr.
- `simvcr install` needs a logged-in user. CI does not need it.

## Tests

- Unit: choosing between terminal, running and new simvcr; fallback without mise; protocol mismatch; the `Host`
  check; the folder names of `separateBy`; a runner that ends mid-test; creating the authority several times at once.
- Integration, with a launch agent label, port and folder of its own so that a developer's installation is untouched:
  replay without a command; record one test through the terminal and return to replay; kill the runner mid-test; kill
  the launcher; two wrapped runs at once; `separateBy`.

## Left to the builder

Names of the requests, the agent's label, the wording of messages, and how the code is split into files. Check first
that the runner's process ID is usable from the Mac, and what macOS does for a project in Documents.

Delivered as a single commit, with the documentation updated.
