# simvcr

Records the network traffic of your UI tests in the iOS Simulator, one recording per test, and replays it later
without any network. Your app is not changed.

It works for `URLSession`, including background sessions, and for `WKWebView`.

## Install

```sh
mise use github:plu/simvcr
```

While this repository is private, mise needs a GitHub token that can read it, for example
`GITHUB_TOKEN="$(gh auth token)" mise use github:plu/simvcr`.

simvcr needs a Mac with Apple silicon and macOS 26 or later.

Add this repository as a Swift package and link `SimVCRTesting` to your **UI test target**, not to your app. Then
add one line to the base class of your UI tests, before the app is launched:

```swift
import SimVCRTesting
import XCTest

@MainActor
class UITestCase: XCTestCase {
  let app = XCUIApplication()

  override func setUp() async throws {
    try SimVCR.start(for: self)
    app.launch()
  }
}
```

The end of the test is reported automatically. The app is terminated right after the test method, before `tearDown`.
To use the app after the test, for example for a screenshot, call `addTeardownBlock` after `SimVCR.start`.

## Use

```sh
simvcr record --dir Recordings -- xcodebuild test -scheme MyApp -destination '…'
simvcr replay --dir Recordings -- xcodebuild test -scheme MyApp -destination '…'
```

To run tests from Xcode, leave out the `--` and the command. simvcr then runs until you press Ctrl-C.

Each test has its own file, such as `Recordings/LoginTests/testLogin.json.gz`. Recording a test again replaces its
file, but only if the test passes.

If the Mac's network changes during a test, for example because a VPN connects, the test fails and asks you to run it
again. The simulator drops the proxy for a moment then, so requests could have bypassed simvcr.

## How replay finds a response

A request gets the first unused response that was recorded for the same method, URL and body. So if a test loads
`/users` three times, it gets the three responses in their original order.

The order of query items, form fields and JSON keys does not matter. Headers are not compared.

A response that broke off while recording breaks off again. One that was still open at the end of the test, such as an
event stream, stays open.

If there is no response left, because the request was never recorded or all its recordings are used, simvcr
closes the connection, so the app sees it as offline. The test goes on, and simvcr lists these requests by host when
it ends:

```
simvcr: 14 requests in 3 of 20 tests had no recording:
simvcr:   app-measurement.com: 12 requests blocked in 2 tests
simvcr:   api.example.com: 2 requests blocked in 1 test
```

That way a new SDK in the app does not break every test. Two options change it:

- `simvcr replay --strict` answers such a request with status 599 and fails the test with a message like this:

  ```
  simvcr has no response for GET https://api.example.com/users: all 3 recordings are already used
  ```

- `simvcr replay --record-missing` passes such a request on to the real server and adds it to the test's recording
  if the test passes. The rest still comes from the recording, so the network is needed only for what is new.

### GitHub Actions

When `GITHUB_ACTIONS` is `true`, simvcr adds a table of these requests by host to the job summary, and one
annotation per host: a warning for blocked requests, an error with `--strict`, a notice with `--record-missing`. Query
strings are left out of the summary.

**Start every test from the same state.** If the app was logged in while recording but is not while replaying, it
makes different requests.

## Settings

`Recordings/simvcr.json` is optional, and so is every field:

```json
{
  "ignoreQueryItems": ["timestamp"],
  "ignoreBodyFields": ["requestId"],
  "redactHeaders": ["X-Api-Key"],
  "includeHosts": ["*.example.com", "api.partner.com"],
  "ignoreHosts": ["analytics.example.com"],
  "placeholderImages": ["images.example.com"]
}
```

- `ignoreQueryItems` and `ignoreBodyFields` are left out when requests are compared. Use them for values that change
  in every run.
- `redactHeaders` are saved as `REDACTED`. This always happens to `Authorization`, `Cookie` and cookie values.
  **URLs and bodies are saved as they are**, so check them for secrets, such as tokens in a query, before you commit
  recordings.
- `includeHosts` are the only hosts that are recorded. Without it, every host is. The others still reach the server
  while recording, so the app works, but they are not saved, and during replay they are blocked. They are not listed
  one by one at the end, only counted by host, so you notice when an SDK starts talking to a new one.
- `ignoreHosts` are not recorded either, even if they are included, and are blocked during replay without being
  listed or counted. The default is the hosts that iOS contacts on its own: Apple's, and the phishing check of web
  views. Your list replaces the default, which is in [Rules.swift](Sources/SimVCRCore/Rules.swift).
- `placeholderImages` are hosts whose images are saved without their content, which keeps recordings small. Replay
  sends a transparent PNG of one pixel instead. This applies to complete `2xx` responses with an `image/` type except
  SVG. While recording, the app gets the real image.

In host lists, `*.example.com` covers every subdomain of example.com, and `*` covers every host.

## Limits

- Apps that pin certificates reject simvcr's certificate.
- iOS never uses a proxy for `127.0.0.1`, so those requests are not recorded and reach the real server even during
  replay. Use `localhost` for a server on your Mac; that is recorded.
- Code that does not use the system proxy is not seen. That includes raw sockets and Flutter's default HTTP client.
- iOS decides when a background download starts. On a simulator that has just been started, that can take long.
- WebSockets, gRPC and HTTP/3 are not supported.
- While recording, simvcr connects to servers directly and does not use a proxy set on your Mac.
- The proxy is set through private Apple API. CI tests it with iOS 26 and 27.

## How it works

Every simulator has its own network configuration. simvcr points it to a proxy on your Mac and makes that simulator
trust a certificate authority created on your Mac, in `~/Library/Application Support/simvcr`. Your Mac's own proxy
and trust settings are not touched.

When simvcr ends, even if it is killed, the simulator gets its own proxy setting back. If that ever fails, use
`simvcr reset <simulator ID>`, or restart the simulator. The certificate authority stays trusted in the simulator until
you erase it. Its key never leaves your Mac.

The UI tests talk to simvcr on `127.0.0.1:8973`. Use `--port` to change it. `xcodebuild` started by simvcr is told
about the port; in Xcode, set `SIMVCR_PORT` in the scheme's test environment.

## Development

```sh
mise install
mise run generate          # creates SimVCR.xcworkspace
hk install --mise          # optional: lint before every commit
hk check --all
mise run test:unit
mise run build             # build/bin/simvcr
mise run test:integration  # records and replays a sample app in a new simulator
```
