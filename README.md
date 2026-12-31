# simvcr

Records the network traffic of your UI tests in the iOS Simulator, one recording per test, and replays it later
without any network. Your app is not changed.

It works for `URLSession`, including background sessions, and for `WKWebView`.

## Install

```sh
mise use github:plu/simvcr
```

simvcr needs a Mac with Apple silicon and macOS 26 or later.

Add this repository as a Swift package and link `SimVCRTesting` to your **UI test target**, not to your app. Then
add one line to the base class of your UI tests, before the app is launched:

```swift
import SimVCRTesting
import XCTest

class UITestCase: XCTestCase {
  let app = XCUIApplication()

  override func setUpWithError() throws {
    try SimVCR.start(for: self)
    app.launch()
  }
}
```

The end of the test is reported automatically.

## Use

```sh
simvcr record --dir Recordings -- xcodebuild test -scheme MyApp -destination '…'
simvcr replay --dir Recordings -- xcodebuild test -scheme MyApp -destination '…'
```

To run tests from Xcode, leave out the `--` and the command. simvcr then runs until you press Ctrl-C.

Each test has its own file, such as `Recordings/LoginTests/testLogin.json.gz`. Recording a test again replaces its
file, but only if the test passes.

## How replay finds a response

A request gets the first unused response that was recorded for the same method, URL and body. So if a test loads
`/users` three times, it gets the three responses in their original order.

The order of query items, form fields and JSON keys does not matter. Headers are not compared.

If there is no response left, the app gets status 599 and the test fails with a message like this:

```
simvcr has no response for GET https://api.example.com/users: all 3 recordings are already used
```

**Start every test from the same state.** If the app was logged in while recording but is not while replaying, it
makes different requests.

## Settings

`Recordings/simvcr.json` is optional, and so is every field:

```json
{
  "ignoreQueryItems": ["timestamp"],
  "ignoreBodyFields": ["requestId"],
  "redactHeaders": ["X-Api-Key"],
  "ignoreHosts": ["*.apple.com", "*.apple", "*.icloud.com", "analytics.example.com"]
}
```

- `ignoreQueryItems` and `ignoreBodyFields` are left out when requests are compared. Use them for values that change
  in every run.
- `redactHeaders` are saved as `REDACTED`. This always happens to `Authorization`, `Cookie` and cookie values.
  **Bodies are saved as they are**, so check them for secrets before you commit recordings.
- `ignoreHosts` are not recorded, and are blocked during replay without failing the test. The default is
  the hosts that iOS contacts on its own: Apple's, and the phishing check of web views. Your list replaces the
  default, which is in [Rules.swift](Sources/SimVCRCore/Rules.swift).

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
and trust settings are not touched. When simvcr ends, it removes the proxy setting. If it was killed, use
`simvcr reset <simulator ID>`, or restart the simulator.

The UI tests talk to simvcr on `127.0.0.1:8973`. Use `--port` to change it. `xcodebuild` started by simvcr is told
about the port; in Xcode, set `SIMVCR_PORT` in the scheme's test environment.

## Development

```sh
mise install
mise run generate          # creates SimVCR.xcworkspace
mise run test:unit
mise run build             # build/bin/simvcr
mise run test:integration  # records and replays a sample app in a new simulator
```
