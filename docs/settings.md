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
  "ignoreHosts": ["*.apple.com", "*.apple", "*.icloud.com", "analytics.example.com"]
}
```

- `ignoreQueryItems` and `ignoreBodyFields` are left out when requests are compared. Use them for values that change
  in every run.
- `redactHeaders` are saved as `REDACTED`. This always happens to `Authorization`, `Cookie` and cookie values.
  **URLs and bodies are saved as they are**, so check them for secrets, such as tokens in a query, before you commit
  recordings.
- `ignoreHosts` are not recorded, and are blocked during replay without failing the test. The default is
  the hosts that iOS contacts on its own: Apple's, and the phishing check of web views. Your list replaces the
  default, which is in [Rules.swift](https://github.com/plu/simvcr/blob/main/Sources/SimVCRCore/Rules.swift).
