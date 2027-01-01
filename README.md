<p align="center">
  <a href="https://plu.github.io/simvcr/"><img src="assets/banner.svg" alt="simvcr" width="800"></a>
</p>

<p align="center">
  Records the network traffic of your UI tests in the iOS Simulator, one recording per test,<br>
  and replays it later without any network. Your app is not changed.
</p>

<p align="center">
  <a href="https://plu.github.io/simvcr/getting-started">Get started</a> ·
  <a href="https://plu.github.io/simvcr/replay">How replay works</a> ·
  <a href="https://plu.github.io/simvcr/settings">Settings</a> ·
  <a href="https://plu.github.io/simvcr/limits">Limits</a>
</p>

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
simvcr record -- xcodebuild test -scheme MyApp -destination '…'
simvcr replay -- xcodebuild test -scheme MyApp -destination '…'
```

To run tests from Xcode, run `simvcr install` once. Cmd+U then replays, and `simvcr record` in a terminal turns
recording on for your project until you press Ctrl-C. See
[Run tests from Xcode](https://plu.github.io/simvcr/getting-started#run-tests-from-xcode).

Each test has its own file, such as `Recordings/LoginTests/testLogin.json.gz`, next to the file that calls
`SimVCR.start`. [Another folder](https://plu.github.io/simvcr/getting-started#choose-the-folder) is possible. Recording a test again replaces its
file, but only if the test passes.

If the Mac's network changes during a test, for example because a VPN connects, the test fails and asks you to run it
again. The simulator drops the proxy for a moment then, so requests could have bypassed simvcr.

**Start every test from the same state.** If the app was logged in while recording but is not while replaying, it
makes different requests.

**Check recordings for secrets before you commit them.** URLs and bodies are saved as they are. See
[Settings](https://plu.github.io/simvcr/settings) for what is redacted.

## Documentation

- [How replay finds a response](https://plu.github.io/simvcr/replay)
- [Commands](https://plu.github.io/simvcr/commands) and [settings](https://plu.github.io/simvcr/settings)
- [How simvcr works](https://plu.github.io/simvcr/how-it-works) and its [limits](https://plu.github.io/simvcr/limits)
- [Contributing](https://plu.github.io/simvcr/contributing)
