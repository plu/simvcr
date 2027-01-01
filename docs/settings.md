---
description: The optional fields of simvcr.json.
---

# Settings

`Recordings/simvcr.json` is optional, and so is every field:

```json
{
  "ignoreQueryItems": ["timestamp"],
  "ignoreBodyFields": ["requestId"],
  "redactHeaders": ["X-Api-Key"],
  "includeHosts": ["*.example.com", "api.partner.com"],
  "ignoreHosts": ["*.apple.com", "*.apple", "*.icloud.com", "analytics.example.com"],
  "placeholderImages": ["images.example.com"]
}
```

- `ignoreQueryItems` and `ignoreBodyFields` are left out when requests are compared. Use them for values that change
  in every run.
- `redactHeaders` are saved as `REDACTED`. This always happens to `Authorization`, `Cookie` and cookie values.
  **URLs and bodies are saved as they are**, so check them for secrets, such as tokens in a query, before you commit
  recordings.
- `includeHosts` are the only hosts that are recorded. Without it, every host is. The others still reach the server
  while recording, so the app works, but they are not saved, and during replay they are blocked. They are not listed
  one by one at the end, only counted by host, so you notice when an SDK starts talking to a new one.
- `ignoreHosts` are not recorded either, even if they are included, and are blocked during replay without being
  listed or counted. The default is the hosts that iOS contacts on its own: Apple's, and the phishing check of web
  views. Your list replaces the default, which is in
  [Rules.swift](https://github.com/plu/simvcr/blob/main/Sources/SimVCRCore/Rules.swift).
- `placeholderImages` are hosts whose images are saved without their content, which keeps recordings small. Replay
  sends the simvcr logo instead, a PNG of 256 × 256 pixels. This applies to complete `2xx` responses with an `image/`
  type except SVG. While recording, the app gets the real image.

In host lists, `*.example.com` covers every subdomain of example.com, and `*` covers every host.
