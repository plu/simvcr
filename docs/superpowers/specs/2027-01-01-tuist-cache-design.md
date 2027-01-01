# Tuist cache and fnox

**Why:** CI compiled the same packages and ran the same unit tests again on every run.

- `Tuist.swift` connects the repository to `plu/simvcr`. Login is optional, so clones and forks build without an account.
- Only external packages come from the cache. CI on `main` fills it, in Debug and Release; pull requests only read it.
- Tuist's server remembers which test targets passed. This replaces the GitHub cache of that list.
- `fnox.toml` has `TUIST_TOKEN` in the `ci` profile. The token is limited to this project. It is encrypted for the
  maintainer and for a post-quantum age key that only this repository's CI uses, the GitHub secret `FNOX_AGE_KEY`.
- Tag builds compile the executable completely from source. Pull requests and `main` use the cache for it. A release
  runs the integration tests with the executable it publishes.

## Approaches

- **Token in fnox** (chosen): the same setup as the maintainer's other projects.
- **GitHub OIDC:** no stored token, but the repository must be connected in Tuist, and it does not use fnox.
- **Tuist's Xcode compilation cache:** could make the Release build faster, but needs a background service. Not now.
