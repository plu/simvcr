---
description: The commands and options of simvcr.
---

# Commands

## simvcr record

```sh
simvcr record --dir <folder> [--port <port>] [-- <command>]
```

Records every test that passes. Recording a test again replaces its file.

## simvcr replay

```sh
simvcr replay --dir <folder> [--strict | --record-missing] [--port <port>] [-- <command>]
```

Answers from the recordings, without any network. [Requests without a recording](./replay#when-there-is-no-response-left)
are blocked and listed at the end, unless you use one of these options:

| Option | Meaning |
| --- | --- |
| `--strict` | Fail a test that makes a request without a recorded response. |
| `--record-missing` | Pass these requests to the real server, and add them to the recording if the test passes. |

## Options of record and replay

| Option | Meaning |
| --- | --- |
| `--dir` | The folder with the recordings. Required. |
| `--port` | The port the UI tests talk to. The default is 8973. |
| `-- <command>` | A command to run, such as `xcodebuild test`. simvcr ends with its exit status. Without one, simvcr runs until you press Ctrl-C. |

## simvcr reset

```sh
simvcr reset <simulator ID>
```

Removes the proxy from a simulator, in case simvcr could not do it itself. `xcrun simctl list devices` shows the IDs.
