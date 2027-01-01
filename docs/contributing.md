---
description: Build and test simvcr.
---

# Contributing

```sh
mise install
mise run generate          # creates SimVCR.xcworkspace
hk install --mise          # optional: lint before every commit
hk check --all
mise run test:unit
mise run build             # build/bin/simvcr
mise run test:integration  # records and replays a sample app in a new simulator
```

With access to the Tuist project, `tuist auth login` makes builds use its cache. Without, everything is built from source.

`mise run docs:dev` serves this site, and `mise run docs:build` builds it and checks its links.
