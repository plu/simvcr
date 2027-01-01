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
simvcr replay --dir <folder> [--port <port>] [-- <command>]
```

Answers from the recordings, without any network.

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
