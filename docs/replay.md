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

## Start from the same state

Start every test from the same state. If the app was logged in while recording but is not while replaying, it
makes different requests.

If a value changes in every run, such as a timestamp, leave it out of the comparison with the [settings](./settings).
