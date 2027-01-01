---
description: What simvcr cannot record.
---

# Limits

- Apps that pin certificates reject simvcr's certificate.
- iOS never uses a proxy for `127.0.0.1`, so those requests are not recorded and reach the real server even during
  replay. Use `localhost` for a server on your Mac; that is recorded.
- Code that does not use the system proxy is not seen. That includes raw sockets and Flutter's default HTTP client.
- iOS decides when a background download starts. On a simulator that has just been started, that can take long.
- WebSockets, gRPC and HTTP/3 are not supported.
- While recording, simvcr connects to servers directly and does not use a proxy set on your Mac.
- `simvcr install` needs a logged-in user, and macOS announces it as a background item. If your project is in
  Documents, Desktop or Downloads, macOS may ask whether simvcr may read that folder.
- A test run from Xcode either records or replays. Turning recording on or off counts from the next run.
- The proxy is set through private Apple API. CI tests it with iOS 26 and 27.
