---
description: How simvcr chooses the recorded response for each request.
---

# How replay works

A request gets the first unused response that was recorded for the same method, URL and body. So if a test loads
`/users` three times, it gets the three responses in their original order.

The order of query items, form fields and JSON keys does not matter. Headers are not compared.

A response that broke off while recording breaks off again. One that was still open at the end of the test, such as an
event stream, stays open.

## When there is no response left

If there is no response left, because the request was never recorded or all its recordings are used, simvcr
closes the connection, so the app sees it as offline. The test goes on, and simvcr lists these requests by host when
it ends:

```
simvcr: 14 requests in 3 of 20 tests had no recording:
simvcr:   app-measurement.com: 12 requests blocked in 2 tests
simvcr:   api.example.com: 2 requests blocked in 1 test
```

That way a new SDK in the app does not break every test. If a test fails because the app needed the response, its
failure message does not mention simvcr, but [its attachment](#find-out-why-a-test-failed) lists the blocked requests.

Two options change what happens to these requests:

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

## Find out why a test failed

`SimVCR.start` attaches `simvcr-traffic.txt` to every test, and Xcode keeps it if the test fails. Look for it in the
test report. It lists the requests of the app in order, and those that were recorded but not requested:

```
LoginTests/testLogin, replayed by simvcr

Requests without a recording, marked with "!": 1. They were blocked, as if the app were offline.

Requests:
   1 GET https://api.example.com/users → 200
!  2 POST https://api.example.com/login → never recorded
       sent: {"user":"jane","device":"X1"}

Recorded, but not requested:
     POST https://api.example.com/login
       sent: {"user":"jane","device":"X2"}
```

Here `device` differs, so it belongs in `ignoreBodyFields` in the [settings](./settings). A test that fails while
recording gets the attachment too, although its recording is not saved.

**The attachment can contain secrets.** It has no headers, but it has full URLs and, for requests without a match, the
first 1000 characters of the body. Keep that in mind if your CI uploads the `.xcresult`.

## Start from the same state

Start every test from the same state. If the app was logged in while recording but is not while replaying, it
makes different requests.

If a value changes in every run, such as a timestamp, leave it out of the comparison with the [settings](./settings).
