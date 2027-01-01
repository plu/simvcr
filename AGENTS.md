# Agent guidelines

- Use [Conventional Commits](https://www.conventionalcommits.org/) for commit messages and pull request titles.
- Every tool comes from `mise.toml`. Tasks are files in `mise/tasks`; run `mise tasks` for a list.
- Before pushing, run `hk check --all` (`hk fix --all` fixes what it can) and `mise run test:unit`. After changing the proxy, the guest, the test helper
  or the sample app, also run `mise run build` and `mise run test:integration`.
- The site is in `docs`, built with VitePress; aube manages its packages. After changing it, run `mise run docs:build`.
- `Sources/SimVCRTesting`, `Integration` and `Guest` must also build with Xcode 26.6; CI checks this.
- Replay must never use the network, and simvcr must never change the Mac's own proxy or trust settings.
- `arbitre update --apply` updates the pinned GitHub Actions.
- To release, push a tag: `git tag v1.2.3 && git push origin v1.2.3`.
