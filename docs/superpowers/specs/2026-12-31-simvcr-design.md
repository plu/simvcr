# simvcr design

Status: approved 2026-12-31.

## Intent

Record the network traffic of XCUITest scenarios running in an iOS Simulator, one recording per test,
and replay it later without any network. Replaces VCRURLSession, which needs code in the app and cannot
see `WKWebView` traffic.

## Goals

- The app under test is not changed. Only the UI test target gets a helper.
- `URLSession` (including background sessions) and `WKWebView` are covered.
- Each test can be recorded and replayed alone, in any order, and in parallel with others.
- A request that has no recorded response is blocked, as if the app were offline, and listed by host when simvcr
  ends, and in the job summary on GitHub Actions. With `replay --strict` it fails the test and is named in the
  failure; with `replay --record-missing` it goes to the real server and is added to the recording.
- `mise use github:plu/simvcr` installs a ready-built command-line tool.
- CI proves record and replay on GitHub's own macOS runners.

## Non-goals for the first version

- WebSockets, gRPC and HTTP/3.
- Apps with certificate pinning, and code that ignores the system proxy.
- Physical devices.

## Anti-goals

- Silently falling back to the real network during replay.
- Changing the Mac's own proxy or trust settings.

## Constraints

- Lives in `~/src/github.com/plu/simvcr`.
- Tuist generates the project; mise pins the tools and holds the tasks (`mise/tasks`, one file each).
- The proxy setting is written through private Apple API (`SCDynamicStore` in `configd_sim`). Verified on
  iOS 27.3; a future runtime could break it.

## Approaches

Capturing the traffic:

1. **Per-simulator proxy (chosen).** Covers web views and needs no app change.
2. Injected `URLProtocol` dylib. No certificate needed, but misses web views and background sessions.
3. Injecting into every simulator process. Tried: the dylib did not load into WebKit's processes.

Marking the start and end of a test:

1. **One line in the base class's `setUp` (chosen).** Explicit and can fail the test.
2. `XCTestObservation`. Automatic but hidden, and failing a test from its end callback may be unreliable.
3. Watching `xcodebuild` output. No test change, but the app can send requests before it is noticed.

## Parts

| Part | Runs | Job |
|---|---|---|
| `simvcr` | Mac | Command line, control server, proxies, recordings |
| `simvcr-guest` | Simulator, via `simctl spawn` | Keeps that simulator's proxy set until simvcr ends |
| `SimVCRTesting` | UI test runner | `SimVCR.start(for:)`; Foundation and XCTest only |

`simvcr-guest` is embedded in the `simvcr` executable and unpacked to a cache folder on first use, so a
release is one file.

`SimVCRTesting` is also offered through a root `Package.swift`, so test targets can add it as a package.

## Commands

    simvcr record [-- xcodebuild test ...]
    simvcr replay [-- xcodebuild test ...]
    simvcr install
    simvcr uninstall
    simvcr reset <udid>

With a command after `--`, simvcr runs it and exits with its status. Without one it serves tests started from Xcode,
through [the launcher](2027-01-01-xcode-launcher-design.md) that `install` sets up. `reset` clears a proxy that was left behind.

## How tests call simvcr

Plain HTTP with JSON, to a control server bound to `127.0.0.1` only. The test runner is a simulator process
and the simulator shares the Mac's loopback interface.

Start:

    POST http://127.0.0.1:<port>/v1/sessions
    {"protocol": 1, "pid": <test runner>, "udid": "<SIMULATOR_UDID>", "test": "LoginTests/testLogin",
     "directory": "/path/to/Recordings"}

    201 {"protocol": 1, "id": "<session>", "mode": "replay"}
    404 {"error": "No recording for LoginTests/testLogin"}

End:

    POST http://127.0.0.1:<port>/v1/sessions/<session>/finish
    {}

    200 {"unmatched": [{"method": "GET", "url": "https://...", "reason": "all 2 recordings used"}],
         "traffic": "<text that the helper attaches to the test>"}

Result, while recording:

    POST http://127.0.0.1:<port>/v1/sessions/<session>/result
    {"result": "passed"}

`finish` comes from a teardown block, which can still fail the test. `tearDown` runs after it and can fail the test
too, so the result comes from an `XCTestObservation`, which runs last but can no longer fail the test.

- The helper sends these with its own `URLSession`, configured to bypass the proxy, and blocks until the
  reply. `start` returns only when the recording is loaded and the proxy is set.
- simvcr picks a free port, unless `--port` sets one. It passes the port to the wrapped `xcodebuild` as
  `TEST_RUNNER_SIMVCR_PORT`, which reaches the test runner as `SIMVCR_PORT`. Without that, the helper asks the launcher.
- When the test runner ends, simvcr drops its open test and removes the proxy.
- If simvcr is not running, `start` throws and the test fails with a message saying so.

`start(for:)` takes the test case and, optionally, the `XCUIApplication`. It registers a teardown block that
terminates the app, sends `finish`, and fails the test if there were unmatched requests.

If the runner crashes without sending `finish`, the next `start` from the same simulator discards the old
session.

## Proxy

- One proxy port per simulator, so parallel clones do not share state. Clones live in a separate device set
  (`~/Library/Developer/XCTestDevices`), which `simctl` must be pointed at. Still to be verified.
- A local certificate authority is created on first use, with its key readable only by the user. It is
  trusted in the simulator with `simctl keychain add-root-cert`, never on the Mac.
- The simulator's `configd` copies the Mac's network settings, and overwrites the proxy when they change. So
  `simvcr-guest` keeps running, sets the proxy again and counts the losses. `finish` fails the test if there was one.
  It removes the proxy when its input closes, which also happens when simvcr is killed.
- When a session starts or ends, open connections from the previous one are closed.
- While recording, cache headers are neutralised, so a cached response cannot hide a request.

## Recordings

One file per test: `Recordings/LoginTests/testLogin.json.gz`. It is gzip-compressed JSON holding the requests,
statuses, headers and order, with bodies embedded as base64. Readable diffs are not a goal; to inspect one,
use `gunzip -c testLogin.json.gz | jq`.

- Failed connections are recorded too, and replayed as failures. So are responses that broke off, and requests and
  responses that were still open when the test ended.
- `Authorization`, `Cookie` and `Set-Cookie` values are redacted. `Set-Cookie` keeps the cookie's name and
  attributes. URLs and bodies are not redacted.
- The file is written when the test ends, and replaces the old one in a single step, only if the test passed.
  A failed run leaves the old recording in place. A skipped test is saved only if it has no recording yet.

## Matching and consuming

1. A request matches a record with the same method, URL and body. JSON bodies are compared by value, not by
   key order. Headers are not compared.
2. The first unused matching record, in recorded order, is returned and marked used. This is one atomic step,
   so concurrent requests never get the same record.
3. If nothing matches, the proxy answers 599 and reports the request in `finish`, saying whether it was never
   recorded or all its records were used.
4. Unused records are logged but do not fail the test.

`Recordings/simvcr.json` can list query items and JSON body fields to ignore when matching, extra
headers to redact, and hosts to ignore. Ignored hosts are not saved while recording; during replay they are
blocked but not reported. iOS's own background traffic to Apple hosts is ignored by default.

Responses replay immediately, without the original delay.

## Testing

- **Unit tests:** matching, consuming, redaction and the recording format.
- **Proxy tests:** against a local HTTPS server, without a simulator.
- **Integration tests:** a sample app using `URLSession` and `WKWebView`, with real XCUITests. `mise run
  test:integration` runs them the same way locally and in CI:
  1. Start a local HTTPS server and record. No internet is involved, so outside services cannot break CI.
  2. Stop the server and replay. Every test must pass.
  3. Check the failure cases: a request that was never recorded, a used-up record, and simvcr not running
     must each fail the test with the right message.
  4. Replay in parallel on two simulator clones.

  Repeated requests to one URL with different responses are part of the sample tests. The app requests made-up
  hostnames; a test-only setting makes simvcr connect those to the local server and trust its certificate.

## CI

GitHub-hosted runners only. Every job uses the tools pinned in `mise.toml` and runs mise tasks.

`ci.yml`, on pull requests and pushes to `main`, and called by the release workflow:

| Job | Runner | Does |
|---|---|---|
| Lint | `macos-26` | `hk`: SwiftFormat, SwiftLint and arbitre |
| Build and unit tests | `xcode-27`, Xcode 27.2 | Unit and proxy tests; builds the release executable and uploads it |
| Integration, iOS 27 | `xcode-27`, Xcode 27.2, iOS 27.2 | Integration tests with the uploaded executable |
| Integration, iOS 26 | `macos-26`, Xcode 26.6, iOS 26.5 | The same, with the same executable |

`xcode-27` is GitHub's image with Xcode 27; `macos-26` stops at Xcode 26.6. Testing both iOS versions matters
because the proxy setting uses private API. The sample app, UI tests and `SimVCRTesting` must therefore
also build with Xcode 26.6. Failed integration jobs upload the `.xcresult`, simvcr's log and the
recordings.

## Release

`release.yml`, on a pushed tag like `v1.2.3`:

1. Reject a tag that is not a version, or is not newer than the latest release.
2. Run all of `ci.yml` on the tagged commit.
3. Publish the executable those integration tests used, not a rebuild. Its version is the tag's.
4. Attach `simvcr-1.2.3-macos-arm64.tar.gz` (the executable and the license) and `SHA256SUMS` to a GitHub
   Release with generated notes, with a build provenance attestation, which mise verifies on install.
5. Install the published release with mise on a clean runner and run `simvcr --version`.

The executable is arm64 only, needs macOS 26 or later, and is signed ad hoc. That is enough for installs through
mise; a copy downloaded with a browser would be stopped by Gatekeeper. Developer ID signing and
notarization can be added later without changing the asset.

## Left to the builder

Module layout, the HTTP library (SwiftNIO expected), and the exact JSON field names in recordings.
