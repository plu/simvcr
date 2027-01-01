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

If there is no response left, the app gets status 599 and the test fails with a message like this:

```
simvcr has no response for GET https://api.example.com/users: all 3 recordings are already used
```

## Start from the same state

Start every test from the same state. If the app was logged in while recording but is not while replaying, it
makes different requests.

If a value changes in every run, such as a timestamp, leave it out of the comparison with the [settings](./settings).
