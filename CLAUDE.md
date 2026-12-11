# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Read the folder's AGENTS.md first

One repo for both apps, the relay and their shared packages. Each folder keeps its own rules, specs and verification — read its `AGENTS.md` before changing anything in it:

- `ios/AGENTS.md` (plus a per-subsystem `AGENTS.md` under `ios/OpenCode/<Subsystem>/` and area specs in `ios/docs/`)
- `android/AGENTS.md` (plus parity docs in `android/docs/parity/`)
- `relay/README.md` (protocol, secrets and deployment)
- `packages/voice-lab/`, `packages/voice-logs/`

Those files are canonical and far more detailed than this one. When behaviour changes, update the relevant spec/doc in the same commit.

## Repository layout

| Folder | What | Stack |
| --- | --- | --- |
| `ios/` | OpenCode for iOS — the reference app | SwiftUI, TCA, `Project.swift` (Tuist-style) |
| `android/` | OpenCode for Android — a port of the iOS app | Kotlin, Jetpack Compose, Material 3 Expressive |
| `relay/` | Notify relay: session-finished callbacks → APNs/FCM | Cloudflare Worker, Bun, TypeScript |
| `packages/` | `voice-lab` (voice test lab) and `voice-logs` (developer log sink) | TypeScript, Bun/Worker |

## Branches and releases

Default branch is `dev`; everything merges there via PR. Each project ships independently from `.github/workflows/`: apps release from `dev` by tag (`ios/v*` builds in Xcode Cloud, `android/v*` to Google Play); the relay deploys its dev stage from `dev`, and the live relay when `production` is fast-forwarded from `dev`. Never cut releases by hand or bump versions yourself.

## Commands

### Android (`android/`)

```sh
scripts/check.sh                     # the one check: translations, assembleDebug, lintDebug, testDebugUnitTest (all modules)
scripts/check.sh :feature:composer   # one module (+ its dependencies)
```

- JDK 17 required. Gradle memory is capped in `gradle.properties` for concurrent agents — don't raise it, don't run `./gradlew clean` on the whole project.
- Emulator: `scripts/emu.sh boot|install|shot <out.png>|kill [port]` (AVD `OpenCode_API_36`, headless).
- Fixture server for manual connection tests: `python3 ../ios/scripts/session-lab.py serve` (REST/SSE on 127.0.0.1:4110; from the emulator use `http://10.0.2.2:4110`).
- UI text lives in string resources, never Kotlin literals. After changing English UI text run `python3 scripts/translate.py all` and `python3 scripts/translations.py all`.

### iOS (`ios/`)

- `OpenCode.xcodeproj` is gitignored; it's materialized from `Project.swift` via `keel ensure` or `scripts/ensure-project.sh` (~2 ms when clean; test scripts run it automatically).
- Tests: `scripts/test-tier.sh smoke`, `scripts/test-tier.sh area <name>`, or `scripts/test-tier.sh changed` (unit tests only by default; UI tests need `--ui` or `OPENCODE_ALLOW_UI_TESTS=1`). Don't run full/motion tiers or whole UI-test sweeps as routine checks.
- Enforced style: `python3 scripts/correct-check.py` (view side effects, error copy, haptics, tap targets, singletons). UI tests need a `// test-tier: <area>` line.
- Run builds and simulator tests through `~/bin/mac-sim-lease -- <cmd>` or `hivemind run -- <cmd>`, never bare `xcodebuild`.
- iOS 26.0 minimum, set only in `Project.swift`. Never pass `IPHONEOS_DEPLOYMENT_TARGET` to `xcodebuild`.

### Relay (`relay/`)

```sh
bun install
bun run typecheck
bun test
bun run dev        # local dev; secrets from a gitignored .dev.vars
```

CI also runs `bun run deploy:dry-run`. The relay stores nothing and never logs; the v2 notify payload is E2E-encrypted (AES-256-GCM box the relay cannot open).

## Architecture

### iOS is the spec; Android is the port

- The Android app mirrors the iOS app. When porting or comparing, read the Swift source (`../ios` from `android/`), not just the docs.
- Ported code keeps iOS type and function names where sensible so the codebases diff side by side. Every iOS file is tracked in `android/docs/parity/<area>.md`; update the row in the same commit.
- Android diverges on purpose for motion (transcript list, media viewer, autocomplete, Catch Up cards, page stack, + menu — all Android-native), visuals (desktop design system: Inter/OpenMono, flat surfaces, hairline borders — not iOS glass), and translations. Where it differs on purpose, say so in the parity row.
- The Android module graph (`:app`, `:core`, `:server`, `:feature:*`, `:devtools`) is fixed and acyclic — never edit `settings.gradle.kts` or add an upward dependency edge; move shared types down to the lowest module that needs them.

### Both apps share one architecture (TCA-style)

- Reducers own durable state, navigation and cancellable I/O; plain objects own per-frame motion, audio meters and byte batching. Never call `reduce` recursively — use private helpers.
- Every service is a dependency client (`@Dependency` on iOS, `DependencyKey` on Android), never a business singleton. Hot loops resolve a client once.
- No side effects in views/composables: clipboard, URL opening, file I/O and network go through actions and dependencies. List rows never hold stores.
- Shared keys (`SharedKeys`, same names and defaults on both platforms) are mutated only in reducers, only when the value changes.
- Test with exhaustive `TestStore` (Android keeps iOS test names so suites diff side by side). Unit tests run under isolation guards — no leaked shared state, unmocked network, or extra windows.
- Logging only through `AppLog` (categories `send`, `network`, `stream`, `voice`, `app`, `perf`): IDs, counts, lengths, statuses, timings — never tokens, credentials, server addresses, pairing codes, message text or file contents.
- One haptic vocabulary played through the haptics client; answer the press, not the animation.
- Unfinished features gate behind Experimental, off by default.

### Server contract (both apps)

- V2 API only, no fallbacks: `/api/info`, `/api/form`, session `/inbox`, experimental `/wait`, `opencode pair` codes.
- REST snapshots are authoritative; SSE invalidates and projects. Never re-append text deltas when reconciling, and never turn a failed request into empty state.
- Every request goes through `OpenCodeClient` + `NetworkRetry` (exactly one retry layer).
- `location[directory]`-scoped reads boot a whole server-side service graph — never fan them out over history; bound them to a small hot set.

### Push notifications span three codebases

Push is native in OpenCode itself (`packages/core/src/push` in the `anomalyco/opencode` repo). A change to the wire format touches that repo, `relay/`, and both apps together. The relay protocol (v2 register/notify, sealed callback URLs, E2EE boxes) is specified in detail in `relay/README.md`.

## UI vocabulary (both apps, one voice)

A conversation is a **session** (never chat/thread); a child session is a **subagent**; a command the agent started is a **shell**; a permission/question/form is a **pending request** ("Needs your input"); an undelivered user message is **steering** or **queued**; busy is **Working**; a cut-short turn is **interrupted**; swiping through unread sessions is **Catch Up**.

- Title Case for buttons, menus, titles, toggles, empty states; sentence case for status and errors. No trailing period on labels.
- Errors read "Couldn't <verb> <noun>" — never "Could not" or "Unable to" — with the typographic apostrophe.
- Stop is the verb the person taps; what it leaves behind is **interrupted**.
