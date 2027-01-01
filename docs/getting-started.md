---
description: Install simvcr, add one line to your UI tests, then record and replay them.
---

# Getting started

simvcr records the network traffic of your UI tests in the iOS Simulator and replays it later without any network.

## Install

```sh
mise use github:plu/simvcr
```

simvcr needs a Mac with Apple silicon and macOS 26 or later.

## Prepare your UI tests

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

## Record and replay

```sh
simvcr record -- xcodebuild test -scheme MyApp -destination '…'
simvcr replay -- xcodebuild test -scheme MyApp -destination '…'
```

Each test has its own file, such as `Recordings/LoginTests/testLogin.json.gz`, in a folder next to the file that
calls `SimVCR.start`. Recording a test again replaces its file, but only if the test passes.

If the Mac's network changes during a test, for example because a VPN connects, the test fails and asks you to run it
again. The simulator drops the proxy for a moment then, so requests could have bypassed simvcr.

## Choose the folder

To keep the recordings somewhere else, pass the folder, relative to the file that calls `SimVCR.start` or absolute:

```swift
try SimVCR.start(for: self, recordings: "../Recordings")
```

[Settings](./settings) in `simvcr.json` belong in the same folder.

The path of that file is fixed when the tests are built. If you build them in one place and run them in another, for
example on two CI machines, pass the folder in an environment variable. Without the variable, the default folder is used:

```swift
try SimVCR.start(for: self, recordings: ProcessInfo.processInfo.environment["RECORDINGS"])
```

```sh
TEST_RUNNER_RECORDINGS="$PWD/MyAppUITests/Recordings" simvcr replay -- xcodebuild test-without-building …
```

If your own helper in a shared package calls `SimVCR.start`, let it take `filePath: StaticString = #filePath` and pass
that on. Otherwise simvcr looks for the folder next to the helper.

## Run tests from Xcode

Do this once per Mac:

```sh
simvcr install
```

From then on, **Cmd+U** and the diamonds next to your tests replay. There is nothing to start and nothing to change in
your scheme. Each project uses the simvcr version that its `mise.toml` selects, so there is nothing to do after an
update either. Without mise, run `simvcr install` again after an update.

If a test fails because your app made a request that has no recording, [the test's
attachment](./replay#find-out-why-a-test-failed) lists it.

To record, for example a single test, turn recording on in a terminal and run the test in Xcode:

```sh
simvcr record
```

Run it anywhere in your project. Recording is on for all tests in that Git repository until you press Ctrl-C. Other
projects keep replaying.

## iPhone, iPad and iOS versions

All simulators share one recording per test. That is fine even if they send different headers, because
[headers are not compared](./replay). If your app makes different requests on iPad, keep the recordings apart:

```swift
try SimVCR.start(for: self, separateBy: .device)
```

iPhone and iPad then have folders of their own, such as `Recordings/ipad/LoginTests/testLogin.json.gz`, and you record
the tests on both. `[.device, .iOSVersion]` also separates the major versions of iOS, as in `ipad-ios26`. Every
combination has to be recorded, so use it only for tests that need it.

## Start from the same state

Two tests that start differently make different requests, so **start every test from the same state**. Read
[how replay works](./replay) before you record a large suite.
