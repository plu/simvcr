---
description: The commands and options of simvcr.
---

# Commands

## simvcr record

```sh
simvcr record [--port <port>] [-- <command>]
```

Records every test that passes. Recording a test again replaces its file. The tests say [where the recordings
are](./getting-started#choose-the-folder).

Without a command, it turns recording on for [tests from Xcode](./getting-started#run-tests-from-xcode), until you
press Ctrl-C. It counts for the Git repository that you run it in, or for the current folder if there is none. This needs `simvcr install`.

## simvcr replay

```sh
simvcr replay [--strict | --record-missing] [--port <port>] [-- <command>]
```

Answers from the recordings, without any network. [Requests without a recording](./replay#when-there-is-no-response-left)
are blocked and listed at the end, unless you use one of these options:

| Option | Meaning |
| --- | --- |
| `--strict` | Fail a test that makes a request without a recorded response. |
| `--record-missing` | Pass these requests to the real server, and add them to the recording if the test passes. |

Without a command, tests from Xcode in this repository get these options until you press Ctrl-C. You do not need it
for plain replay: `simvcr install` is enough.

## Options of record and replay

| Option | Meaning |
| --- | --- |
| `--port` | The port the UI tests talk to. By default, simvcr picks a free one and the tests learn it by themselves. With `--port` and without a command, the tests must set `SIMVCR_PORT`. |
| `-- <command>` | A command to run, such as `xcodebuild test`. simvcr ends with its exit status. Without one, simvcr serves tests from Xcode until you press Ctrl-C. |

## simvcr install

```sh
simvcr install
```

Lets tests from Xcode start simvcr by themselves. Needed once per Mac, not for `simvcr record` and `simvcr replay` with
a command. See [how it works](./how-it-works#tests-from-xcode).

## simvcr uninstall

```sh
simvcr uninstall
```

Undoes `simvcr install`.

## simvcr reset

```sh
simvcr reset <simulator ID>
```

Removes the proxy from a simulator, in case simvcr could not do it itself. `xcrun simctl list devices` shows the IDs.
