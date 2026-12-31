# Agent guidelines

- Use [Conventional Commits](https://www.conventionalcommits.org/) for commit messages and pull request titles.
- Every tool comes from `mise.toml`. Tasks are files in `mise/tasks`; run `mise tasks` for a list.
- Before pushing, run `mise run lint` and `mise run test:unit`. After changing the proxy, the guest, the test helper
  or the sample app, also run `mise run build` and `mise run test:integration`.
- `Sources/SimVCRTesting`, `Integration` and `Guest` must also build with Xcode 26.6; CI checks this.
- Replay must never use the network, and simvcr must never change the Mac's own proxy or trust settings.
- To release, push a tag: `git tag v1.2.3 && git push origin v1.2.3`.
