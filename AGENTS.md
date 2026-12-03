# OpenCode Mobile: agent rules

One repo for both apps, the relay and their shared packages. Read the AGENTS.md of the folder you
work in before changing it; each keeps its own rules, specs and verification.

- iOS: [ios/AGENTS.md](ios/AGENTS.md)
- Android: [android/AGENTS.md](android/AGENTS.md) (iOS is the spec; parity map in `android/docs/parity`)
- Relay: [relay/README.md](relay/README.md)
- Packages: `packages/*`

- Default branch is `dev`. Releases are per project tags (`ios/v*`, `android/v*`, `relay/v*`).
- Push notifications are native in OpenCode (`packages/core/src/push` in anomalyco/opencode). A change
  to the wire format touches that, `relay`, and both apps together.
