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
simvcr record --dir Recordings -- xcodebuild test -scheme MyApp -destination '…'
simvcr replay --dir Recordings -- xcodebuild test -scheme MyApp -destination '…'
```

To run tests from Xcode, leave out the `--` and the command. simvcr then runs until you press Ctrl-C.

Each test has its own file, such as `Recordings/LoginTests/testLogin.json.gz`. Recording a test again replaces its
file, but only if the test passes.

If the Mac's network changes during a test, for example because a VPN connects, the test fails and asks you to run it
again. The simulator drops the proxy for a moment then, so requests could have bypassed simvcr.

Two tests that start differently make different requests, so **start every test from the same state**. Read
[how replay works](./replay) before you record a large suite.
