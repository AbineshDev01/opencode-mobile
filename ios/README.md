# OpenCode for iOS

<img width="1672" height="941" alt="image" src="https://github.com/user-attachments/assets/5889b3e5-0b15-403d-b901-ba82d2217bf5" />

Native SwiftUI client for OpenCode V2, using the Composable Architecture. The image
above is an earlier product snapshot; use the native review lab for current UI.

## Sessions

The session drawer is the only session list. The app opens the last session you
viewed on the saved server (its persisted transcript draws the first frame while
the server revalidates), or a draft when nothing is remembered. A drawer button
or one horizontal drag reveals the drawer: **Pinned** first, in your order, then
**Recents**. Rows carry a quiet indicator (orange needs your input, blue unread,
a running mark while the agent works); search filters both, and a hold offers
Pin, Read, Mute and Delete. A **New Session** pill and Settings sit at the bottom.
Details: [drawer-and-settings.md](docs/drawer-and-settings.md).

Agent-facing specs for each area are indexed in [AGENTS.md](AGENTS.md).

## Build and test

Use a leased **iPhone 17 Pro Max** simulator. The deployment target is iOS 26;
`Project.swift` is the source of truth, and `OpenCode.xcodeproj` is generated
deterministically (and gitignored):

```sh
scripts/ensure-project.sh
~/bin/mac-sim-lease -- scripts/test-tier.sh unit    # also smoke, area <name>, changed
```

`unit` and `smoke` run `OpenCodeTests`; add `--ui` for the UI tiers
([TestPlans/README.md](TestPlans/README.md)). Native interaction tests use
`OpenCodeApprovals` and their documented fixture/Drive servers. Keep
`Package.resolved` committed. HotReloadKit is opt-in through
`scripts/hotreload-local.sh`; the normal project does not require its checkout.

## Release through Xcode Cloud

Builds come only from Xcode Cloud. `.github/workflows/ios-release.yml` (at the repo root)
cuts a GitHub Release of `dev` at noon and 6 p.m. Central when `ios/` has new
commits; its `ios/v*` tag starts the existing workflow, which archives, numbers and
uploads the build and distributes it to external TestFlight. Pushing `dev`
doesn't build. This repository uses `dev`; `v2` refers to the separate
OpenCode server repository.

Never cut a release by hand (no `gh release create`, release scripts or manual
workflow runs). Never archive or upload a build yourself or pick a build number:
an outside upload takes Xcode Cloud's next number and fails its runs. A release is not
proof of a successful build or available beta: verify the cloud result,
processing, assignment to **External**, and Beta App Review status. Missing
local App Store Connect access can block verification, not an authorized
release. Version changes require an explicitly approved value. Team identity
and verification rules are in [docs/releasing.md](docs/releasing.md#testflight).

`ci_scripts/ci_post_clone.sh` resolves packages with the selected cloud Xcode
before its strict archive step. TCA provides toolchain-specific manifests, so a
lockfile produced by an older local Swift compiler can omit dependencies required
by a newer cloud compiler. The script starts from the committed pins, reports the
Xcode/Swift versions, and fails immediately if resolution fails. Keep the resulting
cloud dependency graph in mind when comparing local and cloud build results.
Cloud's strict-resolution defaults are overridden only for the reconciliation
command; a second strict check validates the resulting lockfile, and the archive
retains Cloud's strict policy.

## Native UI iteration

- [Session lab](scripts/SESSION_LAB.md): step the SwiftUI app through controlled conversation checkpoints in Simulator.
- [Responsiveness gauntlet](scripts/GAUNTLET.md): a timed, latency-injecting fixture plus `GauntletTests` that prove the session drawer and transcript keep up over a slow link.
- [Feature tour](scripts/FEATURE_TOUR.md): record the paced `TourTests` walkthrough of the real app against the gauntlet fixture.
- [Review gallery](tools/session-review/README.md): capture screenshots and videos, then label and annotate them in a local React companion app.
- [Native UI guidance](docs/native-ui-guidance.md): dated Apple/TCA research and implementation rules.
- [Native test guide](OpenCodeUITests/README.md): schemes, fixtures, and the real-server Drive drawer demo.
