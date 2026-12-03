# OpenCode Mobile: agent rules

One repo for both apps, the relay and their shared packages. Read the AGENTS.md of the folder you
work in before changing it; each keeps its own rules, specs and verification.

- iOS: [ios/AGENTS.md](ios/AGENTS.md)
- Android: [android/AGENTS.md](android/AGENTS.md) (iOS is the spec; parity map in `android/docs/parity`)
- Relay: [relay/README.md](relay/README.md)
- Packages: `packages/*`

- Default branch is `dev`. Releases are per project tags (`ios/v*`, `android/v*`, `relay/v*`).
- A change to the notification wire format touches `packages/notify-plugin`, `relay`, and both apps
  in the same PR.
