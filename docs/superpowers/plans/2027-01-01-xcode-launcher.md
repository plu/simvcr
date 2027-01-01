# Xcode Launcher Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Cmd+U replays without anything to start, and `simvcr record --dir Recordings` in a terminal turns recording on.

**Architecture:** launchd listens on `127.0.0.1:8973` and starts an installed copy of simvcr as a launcher. The launcher
starts the project's own simvcr, found with `mise which`, on a free port and tells the test that port. A simvcr in a
terminal registers with the launcher and takes over its recordings folder.

**Tech Stack:** Swift 6, SwiftNIO, ArgumentParser, launchd, XCTest (helper), Swift Testing (unit tests), Tuist, mise.

**Spec:** `docs/superpowers/specs/2027-01-01-xcode-launcher-design.md`

## Global Constraints

- Conventional Commits. Commit per task; Task 8 squashes everything into one commit.
- `hk check --all` and `mise run test:unit` pass before each commit.
- `Sources/SimVCRTesting`, `Integration` and `Guest` also build with Xcode 26.6. The helper supports iOS 17, so no
  `Synchronization.Mutex` there; it imports only Foundation and XCTest.
- Replay never uses the network. simvcr never changes the Mac's own proxy or trust settings.
- Servers bind to `127.0.0.1` only. Launcher port: 8973.
- Times: a launched simvcr ends 30 seconds after its last runner; the launcher ends after 60 idle seconds.
- Nothing may touch a developer's own launcher during tests: use the environment variables from Task 6.
- No scheme actions or scheme variables in the documentation.

## Review Focus

- The launcher is killed or reinstalled while `simvcr record` runs: recording must still be on for the next run. (Task 6)
- The recordings path has spaces, a symbolic link or a trailing slash: the terminal and the test still meet. (Task 5)
- Two simulators ask for the same folder at once: one simvcr starts, not two. (Task 5)
- `mise which` fails, hangs or names a simvcr too old to be launched: fallback, or a clear failure, never a hang. (Tasks 5, 6)
- Stop, then Cmd+U again at once on the same simulator: the old clean-up must not remove the new proxy. (Task 4)

## Files

| File | Job |
|---|---|
| `Sources/SimVCRCore/FileLock.swift` (new) | Runs a closure while holding a `flock` |
| `Sources/SimVCRTesting/RecordingSeparation.swift` (new) | `separateBy` and its folder names |
| `Sources/SimVCRTesting/HelperProtocol.swift` (new) | The helper's protocol number |
| `Sources/SimVCRProxy/LocalRequest.swift` (new) | Protocol number; refuses requests that a web page could send |
| `Sources/SimVCRProxy/ProcessWatch.swift` (new) | Calls back when a process ends |
| `Sources/SimVCRProxy/ServerDirectory.swift` (new) | Decides which simvcr serves a folder |
| `Sources/SimVCRProxy/LauncherServer.swift` (new) | The launcher's HTTP API |
| `Sources/simvcr/LaunchAgent.swift` (new) | `install` and `uninstall` |
| `Sources/simvcr/Launcher.swift` (new) | The `launcher` subcommand; finds and starts simvcr |
| `Sources/simvcr/Registration.swift` (new) | Registers a simvcr in a terminal |

---

### Task 1: Free ports for wrapped commands

**Files:** those of commit `79361b3`.

**Interfaces:**
- Produces: `ServeOptions.port: Int?`; `runWrapped(_ command: [String], port: Int, _ signals: Signals)`.

- [ ] **Step 1:** `git cherry-pick 79361b3`. Do not take `3ac1f2c` ("Tmp") from that branch.
- [ ] **Step 2:** Run `mise run test:unit`. Expected: PASS. Its integration step runs in Task 7.

### Task 2: Create the certificate authority once

**Files:** Create `Sources/SimVCRCore/FileLock.swift`. Modify `Sources/SimVCRProxy/CertificateAuthority.swift`.
Test: `Tests/SimVCRProxyTests/ProxyTests.swift`.

**Interfaces:**
- Produces: `public func withFileLock<T>(_ file: URL, _ body: () throws -> T) throws -> T`

- [ ] **Step 1: Write the failing test**

```swift
@Test func `authorities created at the same time are the same`() throws {
  let directory = FileManager.default.temporaryDirectory.appending(path: "simvcr-\(UUID().uuidString)")
  defer { try? FileManager.default.removeItem(at: directory) }
  let keys = Mutex<Set<Data>>([])
  DispatchQueue.concurrentPerform(iterations: 8) { _ in
    guard let authority = try? CertificateAuthority(directory: directory) else { return }
    _ = keys.withLock { $0.insert(authority.publicKey) }
  }
  #expect(keys.withLock { $0.count } == 1)
  #expect(try keys.withLock { $0.first } == CertificateAuthority(directory: directory).publicKey)
}
```

- [ ] **Step 2:** Run `mise run test:unit`. Expected: does not compile, `publicKey` is missing. Add the internal
  `var publicKey: Data` (the key's `rawRepresentation`) and run again. Expected: FAIL with more than one key.
- [ ] **Step 3:** Implement `withFileLock`: create the folder, `open(O_CREAT | O_RDWR | O_CLOEXEC, 0o600)`,
  `flock(LOCK_EX)` (repeat on `EINTR`), close afterwards. `CertificateAuthority.init` holds `ca.lock` in its directory
  while it reads or creates the two files.
- [ ] **Step 4:** Run `mise run test:unit`. Expected: PASS.
- [ ] **Step 5:** Commit `fix: create the certificate authority once when simvcr starts twice`.

### Task 3: Separate recordings by device and iOS version

**Files:** Create `Sources/SimVCRTesting/RecordingSeparation.swift`, `Tests/SimVCRCoreTests/RecordingSeparationTests.swift`.
Modify `Sources/SimVCRTesting/SimVCR.swift`, and `Project.swift`: `SimVCRCoreTests` also compiles
`Sources/SimVCRTesting/RecordingSeparation.swift`, because the helper itself only builds for iOS.

**Interfaces:**
- Produces:

```swift
public struct RecordingSeparation: OptionSet, Sendable {
  public static let device: Self, iOSVersion: Self
  /// Nil without any option. `environment` is that of the test runner.
  func folder(environment: [String: String]) -> String?
}
static func start(for testCase: XCTestCase, app: XCUIApplication? = nil, separateBy: RecordingSeparation = []) throws
```

- [ ] **Step 1: Write the failing test**

```swift
struct RecordingSeparationTests {
  private let pad = ["SIMULATOR_MODEL_IDENTIFIER": "iPad16,3", "SIMULATOR_RUNTIME_VERSION": "26.5"]
  private let phone = ["SIMULATOR_MODEL_IDENTIFIER": "iPhone18,3", "SIMULATOR_RUNTIME_VERSION": "27.2"]

  @Test func `folders are named after the device and the major version`() {
    #expect(RecordingSeparation([]).folder(environment: pad) == nil)
    #expect(RecordingSeparation.device.folder(environment: pad) == "ipad")
    #expect(RecordingSeparation.device.folder(environment: phone) == "iphone")
    #expect(RecordingSeparation.iOSVersion.folder(environment: phone) == "ios27")
    #expect(RecordingSeparation([.iOSVersion, .device]).folder(environment: pad) == "ipad-ios26")
  }
}
```

- [ ] **Step 2:** Run `mise run test:unit`. Expected: does not compile.
- [ ] **Step 3:** Implement it: `ipad` if the model starts with `iPad`, otherwise `iphone`; parts joined with `-`.
  `start` sends the test as `<folder>/<Class>/<test>` if there is a folder.
- [ ] **Step 4:** Run `mise run test:unit`. Expected: PASS.
- [ ] **Step 5:** Commit `feat: keep recordings apart by device and iOS version`.

### Task 4: End a test run with its runner

**Files:** Create `Sources/SimVCRProxy/LocalRequest.swift`, `Sources/SimVCRProxy/ProcessWatch.swift`,
`Sources/SimVCRTesting/HelperProtocol.swift`. Modify `SessionManager.swift`, `ControlServer.swift`, `SimVCR.swift`,
`Project.swift` (`SimVCRProxyTests` also compiles `HelperProtocol.swift`), `mise/tasks/test/integration` (its `curl`
call). Test: `Tests/SimVCRProxyTests/ControlTests.swift`.

**Interfaces:**
- Produces:

```swift
public enum SimVCRProtocol { public static let version = 1 }   // SimVCRProxy
enum HelperProtocol { static let version = 1 }                 // SimVCRTesting
enum LocalRequest { static func refusal(of request: HTTPRequest) -> (status: Int, error: String)? }
public final class ProcessWatch: Sendable {                    // also calls back if the process is already gone
  public init(pid: Int32, onExit: @escaping @Sendable () -> Void)
  public func cancel()
}
SessionManager.start(test: String, udid: String, pid: Int32) async throws -> String
SessionManager.directory: URL   // nonisolated
```

- `POST /v1/sessions` takes `{"protocol": 1, "pid": 123, "udid": …, "test": …}` and answers with `protocol` too.

- [ ] **Step 1: Write the failing tests** in `ControlTests`. `Setup.startSession` sends `protocol` and a `pid`
  parameter that defaults to `getpid()`. `sleeper()` starts `/bin/sleep 60` and returns its `Process`.

```swift
@Test func `a runner that ends mid-test gives the simulator its connection back`() async throws {
  // start with pid = sleeper, kill it, wait up to 5 s:
  #expect(setup.simulators.ports.withLock { $0.isEmpty })
  #expect(try await setup.post("/\(id)/finish", "{}").status == 404)
}
@Test func `the end of an old runner leaves the next one alone`() async throws {
  // start with sleeper A, then on the same udid with sleeper B; kill A; wait 1 s:
  #expect(setup.simulators.ports.withLock { $0[setup.udid] } != nil)
  #expect(try await setup.post("/\(second)/finish", "{}").status == 200)
}
@Test func `a start waits for the clean-up of the old runner`() async throws {
  // FakeSimulators.clearProxy takes 300 ms; kill A, start B as soon as clearing began:
  #expect(setup.simulators.calls.withLock { $0.suffix(2) } == ["clear done", "set"])
}
@Test func `another protocol is refused and says what to update`() async throws {
  // protocol missing, and protocol 2:
  #expect(missing.status == 409 && missing.body.contains("Update the SimVCRTesting package"))
  #expect(newer.status == 409 && newer.body.contains("Update simvcr"))
}
@Test func `requests that a web page could send are refused`() async throws {
  #expect(wrongType.status == 415)     // text/plain
  #expect(wrongHost.status == 403)     // Host: evil.test:8973
}
@Test func `a missing recording names the command that records it`() async throws {
  #expect(reply.body.contains("simvcr record --dir"))
}
@Test func `both sides speak the same protocol`() {
  #expect(HelperProtocol.version == SimVCRProtocol.version)
}
```

- [ ] **Step 2:** Run `mise run test:unit`. Expected: does not compile.
- [ ] **Step 3:** Implement `LocalRequest.refusal`: 415 unless `Content-Type` is `application/json`; 403 unless the
  host in `Host`, without its port, is `127.0.0.1`.
- [ ] **Step 4:** Implement `ProcessWatch` with `DispatchSource.makeProcessSource(eventMask: .exit)`. Check
  `kill(pid, 0)` after it is resumed, and call back once only. Refuse a pid below 1 with status 400.
- [ ] **Step 5:** Implement the clean-up in `SessionManager`. It remembers the latest pid per simulator and watches
  each pid once. When a runner ends, drop its sessions and pending recordings. Then, for each simulator whose latest
  pid it still is, set the proxy's session to nil and call `clearProxy`. Keep that clean-up as a `Task` per simulator,
  and let `start` await it before `setProxy`. Log "The test runner ended during <test>" if a session was open.
- [ ] **Step 6:** The helper sends `protocol` and `getpid()`, and fails with "Update simvcr" if the answer has
  another `protocol` or none. The missing-recording answer is
  `No recording for <test>. Record it with: simvcr record --dir "<directory>"`.
- [ ] **Step 7:** Run `mise run test:unit`. Expected: PASS.
- [ ] **Step 8:** Commit `feat: clean up when the test runner ends`.

### Task 5: The launcher's decisions

**Files:** Create `Sources/SimVCRProxy/ServerDirectory.swift`, `Sources/SimVCRProxy/LauncherServer.swift`,
`Tests/SimVCRProxyTests/LauncherTests.swift`. Modify `HTTPServer.swift`.

**Interfaces:**
- Consumes: `LocalRequest`, `ProcessWatch`, `SimVCRProtocol`.
- Produces:

```swift
public protocol LaunchedServer: Sendable {
  var port: Int { get }
  func stop()                                              // closes its input
  func onExit(_ body: @escaping @Sendable () -> Void)
}
public protocol ServerStarting: Sendable {
  func executable(for source: URL) async -> URL            // mise's simvcr, or the installed copy
  func start(_ executable: URL, directory: URL) async throws -> any LaunchedServer
}
public actor ServerDirectory {
  public init(starter: any ServerStarting, linger: Duration = .seconds(30), log: @escaping Log = { _ in })
  public func port(directory: String, source: String, runner: Int32) async throws -> Int
  public func register(directory: String, port: Int, pid: Int32) throws
  public var isIdle: Bool { get }                          // nothing launched and nothing registered
  public func shutdown() async
}
public final class LauncherServer: Sendable {
  public init(directory: ServerDirectory)
  public func start(port: Int) async throws -> Int
  public func start(socket: Int32) async throws
  public func stop() async
}
HTTPServer.start(socket: Int32) async throws               // ServerBootstrap.withBoundSocket
```

- HTTP: `POST /v1/servers` `{protocol, directory, source, pid}` → 200 `{"protocol": 1, "port": 51234}`.
  `POST /v1/registrations` `{protocol, directory, port, pid}` → 200 `{"protocol": 1}`. Conflicts → 409. Everything
  else, including an old helper's `/v1/sessions` → 404 with "Update the SimVCRTesting package".

- [ ] **Step 1: Write the failing tests** against a `FakeStarter` that counts starts and hands out ports from 50001.
  `linger` is 200 ms.

```swift
@Test func `simulators that ask at once share one server`()            // 4 concurrent calls: 1 start, equal ports
@Test func `another folder or version gets its own server`()           // 3 starts for (A, v1), (B, v1), (A, v2)
@Test func `a registered terminal wins, until it ends`()               // its port; after its pid dies, a launched one
@Test func `registering again is fine, a second terminal is refused`() // same pid: ok; other pid: 409 "already"
@Test func `a terminal is refused while tests of that folder run`()    // 409 "Tests are running"
@Test func `a terminal replaces a server that only lingers`()          // the launched server is stopped, 200
@Test func `a server stops after its last runner`()                    // not while 1 of 2 runners lives; then stopped
@Test func `a server that exits is started again`()
@Test func `paths are compared resolved`()                             // "/x/My App/Recordings/", a symlink to it
@Test func `a failed start reaches the test and is tried again`()      // 500 with the message, next call succeeds
@Test func `an old helper and a web page get a clear refusal`()        // 404 "Update the SimVCRTesting package"; 403
@Test func `it serves on a socket that is already bound`()             // bind port 0 by hand, start(socket:), ask
```

- [ ] **Step 2:** Run `mise run test:unit`. Expected: does not compile.
- [ ] **Step 3:** Implement. Servers are keyed by `(resolved directory, executable)` and hold a
  `Task<any LaunchedServer, any Error>`, so that concurrent calls share a start. Resolve with
  `URL.standardizedFileURL.resolvingSymlinksInPath().path`; for a folder that does not exist yet, resolve its parent.
  A runner is added before the start is awaited, so that a server cannot linger away under it.
- [ ] **Step 4:** Run `mise run test:unit`. Expected: PASS.
- [ ] **Step 5:** Commit `feat: add the launcher that picks the simvcr for a test run`.

### Task 6: Commands

**Files:** Create `Sources/simvcr/LaunchAgent.swift`, `Sources/simvcr/Launcher.swift`, `Sources/simvcr/Registration.swift`.
Modify `Sources/simvcr/SimVCRCommand.swift`, `Sources/simvcr/Shell.swift`. Test: `mise/tasks/test/integration`.

**Interfaces:**
- Consumes: `ServerDirectory`, `LauncherServer`.
- Produces: `simvcr install`, `simvcr uninstall`, hidden `simvcr launcher --mise <path>`, hidden flag
  `simvcr replay --launched`; `run(_:_:directory:timeout:)` in `Shell.swift`.
- Environment, for tests only: `SIMVCR_LAUNCHER_LABEL` (default `com.plunien.simvcr.launcher`), `SIMVCR_LAUNCHER_PORT`
  (default 8973), `SIMVCR_LAUNCHER_DIR` (default `~/Library/Application Support/simvcr/bin`).

- [ ] **Step 1: Write the failing integration step** "Install the launcher" at the end of the script, before the two
  simulators. Export the three variables at the top of the script: label `com.plunien.simvcr.integration`, port 8983,
  folder `$out/launcher`. `cleanup` runs `simvcr uninstall`. The step asserts:
  - `simvcr install` twice succeeds, and `launchctl print gui/$(id -u)/$SIMVCR_LAUNCHER_LABEL` finds it.
  - A `curl` to `/v1/servers` with `source` in a folder without simvcr gives a port; `/v1/sessions` on that port works.
  - `simvcr record --dir "$out/Switch"` prints `Recording is on for`; `/v1/servers` then gives its port; after
    `kill -9` of the launcher and 15 seconds it still does; after Ctrl-C it prints `Recording is off.` and gives another.
  - After `simvcr uninstall`, `launchctl print` fails, and `simvcr record` fails and names `simvcr install`.
- [ ] **Step 2:** Run `mise run build && mise run test:integration`. Expected: FAIL, there is no `install`.
- [ ] **Step 3:** `LaunchAgent.install`: copy `Bundle.main.executableURL` to a temporary name and `rename` it over
  the old copy (overwriting a running signed executable in place gets it killed). Find mise with `/usr/bin/which` and at
  `~/.local/bin/mise`; it may be missing. Write `~/Library/LaunchAgents/<label>.plist` with `ProgramArguments`,
  `Sockets.Listener` (`127.0.0.1`, the port), `StandardErrorPath` `~/Library/Logs/simvcr.log`, `EnvironmentVariables`
  with the three variables, and `AbandonProcessGroup` true, so that a launched simvcr can remove its proxies. Then
  `launchctl bootout` and `bootstrap gui/<uid>`; try `bootstrap` again for up to 5 seconds, because `bootout` returns early.
- [ ] **Step 4:** `launcher`: get the socket with `launch_activate_socket("Listener", …)`, which `import Foundation`
  provides. Start `LauncherServer` on it. After 60 seconds of `isIdle`, stop listening and exit 0. At its start, empty
  the log if it is over 10 MB.
- [ ] **Step 5:** `ServerStarting` for real: `mise which simvcr` in the source folder, for at most 10 seconds. Use
  its output only if it is an executable file, otherwise the installed copy. Start it as
  `replay --dir <directory> --launched` with a pipe as input; read the port from the first line of its output, for at
  most 30 seconds. On failure, throw `simvcr at <path> did not start. It may be too old: update it, or run simvcr install.`
- [ ] **Step 6:** `--launched`: pick a free port, print it to standard output, and run until standard input closes,
  then shut down as after Ctrl-C. Its log lines start with the time, as do the launcher's.
- [ ] **Step 7:** `Registration`, for `record` and `replay` without a command and without `--port`: listen on a free
  port, register, and register again every 5 seconds until the end, so that a restarted launcher learns of it. A
  refusal at the start ends simvcr with its message; later ones are logged once. If nothing answers:
  `The launcher is not running. Run: simvcr install`. Print `Recording is on for <dir>. Press Ctrl-C to go back to
  replay.` and `Recording is off.`; for replay, `Replaying from <dir>. Press Ctrl-C to stop.`
- [ ] **Step 8:** The integration steps that run a bare `simvcr replay` use `--port 8984` now.
- [ ] **Step 9:** Run `mise run build && mise run test:integration`. Expected: the new step passes.
- [ ] **Step 10:** By hand: put a folder with a recording into `~/Documents`, ask the launcher for it with `curl`,
  and note whether macOS asks for permission. Correct the "Limits" of the spec if needed.
- [ ] **Step 11:** Commit `feat: add simvcr install and the recording switch`.

### Task 7: The helper asks the launcher

**Files:** Modify `Sources/SimVCRTesting/SimVCR.swift`, `Integration/SampleAppUITests/SampleAppUITests.swift`,
`mise/tasks/test/integration`.

**Interfaces:**
- Consumes: `POST /v1/servers`.
- Produces:

```swift
public static func start(
  for testCase: XCTestCase, app: XCUIApplication? = nil, separateBy: RecordingSeparation = [],
  recordings: String? = nil, filePath: StaticString = #filePath
) throws
```

- [ ] **Step 1: Write the failing integration steps.** `SampleTestCase` passes `recordings:` from
  `RECORDINGS_FOLDER` and `separateBy: .device` if `SEPARATE` is set. Steps, all with plain `ui_test` and no simvcr
  around it unless stated:
  - "Cmd+U": replay passes against `$out/Recordings`; afterwards `simulator_proxy get` is 0 within 5 seconds.
  - "Record one test": with the server running and `simvcr record --dir "$out/Switch"`, one test passes and its file
    exists; after Ctrl-C and with the server stopped, the same test replays.
  - "Stop in Xcode": interrupt `xcodebuild` mid-test and kill the runner; the proxy is 0 within 10 seconds.
  - "Without the launcher": after `uninstall`, the test fails with `Run: simvcr install`. Replaces "Run without simvcr".
  - "Two runs at once": two wrapped runs on two simulators pass. Replaces the step from Task 1.
  - "Separate by device": a wrapped recording is saved at `iphone/MisbehavingTests/testMisbehaving.json.gz`.
- [ ] **Step 2:** Run `mise run test:integration`. Expected: FAIL at "Cmd+U".
- [ ] **Step 3:** Implement. With `SIMVCR_PORT`, use it. Otherwise ask `127.0.0.1:${SIMVCR_LAUNCHER_PORT:-8973}` once
  per process and keep the port, guarded by an `NSLock`; do not keep a failure. `directory` is `recordings`, resolved
  against the folder of `filePath` if relative, and `Recordings` in that folder by default. `source` is that folder.
  If nothing answers: `simvcr is not installed for Xcode. Run: simvcr install`.
- [ ] **Step 4:** Run `mise run build && mise run test:integration`. Expected: `==> Passed`.
- [ ] **Step 5:** Build the helper with Xcode 26.6 if it is installed, otherwise leave it to CI and say so.
- [ ] **Step 6:** Commit `feat: run tests from Xcode without starting simvcr`.

### Task 8: Documentation and a single commit

**Files:** Modify `README.md`, `docs/getting-started.md`, `docs/commands.md`, `docs/how-it-works.md`, `docs/limits.md`,
`docs/superpowers/specs/2026-12-31-simvcr-design.md` ("Commands", "How tests call simvcr").

- [ ] **Step 1:** `getting-started.md`: a section "Run tests from Xcode" with `simvcr install`, Cmd+U, and recording
  one test through the terminal; `separateBy` with the advice to share recordings by default; `recordings:`.
- [ ] **Step 2:** `commands.md`: `install`, `uninstall`, the new meaning of `record` and `replay` without a command, and
  of `--port`. `how-it-works.md`: when the proxy is set and removed, the launcher, `mise which`, the log.
  `limits.md`: the spec's limits. Remove every mention of a fixed port 8973 for tests and of `SIMVCR_PORT` in a scheme.
- [ ] **Step 3:** Run `mise run docs:build`, `hk check --all`, `mise run test:unit`, `mise run build` and
  `mise run test:integration`. Expected: all pass.
- [ ] **Step 4:** `git fetch origin && git rebase origin/main`. If PR #6 has landed, `SimVCR.swift` conflicts: keep its
  attachment and these parameters. Run Step 3 again if anything came in.
- [ ] **Step 5:** `git reset --soft origin/main` and commit everything as
  `feat: run tests from Xcode without starting simvcr`. Leave the branch `feat/free-control-port` alone.
