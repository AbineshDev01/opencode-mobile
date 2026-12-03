# OpenCode Mobile

The OpenCode apps for iOS and Android, the notification relay, and the packages they share.

| Folder | What | Stack |
| --- | --- | --- |
| [ios/](ios/) | OpenCode for iOS | SwiftUI, TCA, Tuist-style `Project.swift` |
| [android/](android/) | OpenCode for Android | Kotlin, Jetpack Compose, Gradle |
| [relay/](relay/) | Notify relay: completion callbacks to APNs and FCM | Cloudflare Worker, Bun |
| [packages/notify-plugin/](packages/notify-plugin/) | OpenCode server plugin that sends encrypted notifications (npm `opencode-mobile-notifications`) | TypeScript |
| [packages/voice-lab/](packages/voice-lab/), [packages/voice-logs/](packages/voice-logs/) | Voice test lab and developer log sink | TypeScript, Worker |

## Branches and releases

`dev` is the only long-lived branch; every change merges there. Each project ships to production
on its own: a `ios/v*`, `android/v*` or `relay/v*` tag cut from `dev` releases only that project.

The workflows copied from the old repos still sit in `ios/.github`, `android/.github` and
`relay/.github`, where GitHub ignores them. They move to the root `.github/workflows` once they are
rewritten for these paths and tags.
