# Session-Switch Autoresearch Log (2026-12-05)

Baseline commit: `3c1390201` (iPhone 17 Pro Max simulator, iOS 27.0, `Mac16,11`, Release + `PERF` via `perf/Perf.xcconfig`).
Raw per-experiment ledger: [`perf/session-switch-results.jsonl`](session-switch-results.jsonl).

## Headline Before vs. After

### Lab suite (`PerformanceLabTests`)

| Metric | Baseline (`20261205T215114Z`) | Final (`20261206T024531Z`) | Delta |
| --- | ---: | ---: | ---: |
| `cached_switch_rtt0_first_frame` | 33 ms | **24 ms** | **-27%** |
| `cached_switch_rtt180_first_frame` | 32 ms | **24 ms** | **-25%** |
| `cached_switch_rtt500_first_frame` | 33 ms | **24 ms** | **-27%** |
| `uncached_switch_rtt0_first_frame` | 156 ms | **59 ms** | **-62%** |
| `uncached_switch_rtt500_first_frame` | 779 ms | **732 ms** | **-6%** |
| `uncached_switch_*_pre_frame_requests` | 3 | **1** | **-67%** |
| `resume_rtt0_data` | 43 ms | **18 ms** | **-58%** |
| `resume_rtt180_data` | 278 ms | **229 ms** | **-18%** |
| `resume_rtt500_data` | 768 ms | **666 ms** | **-13%** |
| `testSwitchSessions.absolute_memory_physical` | 64.5 MB | **65.0 MB** | +0.5 MB (0 flagged) |
| `memory_9_sessions_growth` | 0.0 MB | **0.0 MB** | 0 |

### Baseline suite (`PerformanceBaselineTests`, 3 iterations)

| Metric | Baseline (`20261205T221409Z`) | Final (`20261206T031548Z`) | Delta |
| --- | ---: | ---: | ---: |
| `switch.loopback.switch_rows` | 33 ms | **24 ms** | **-27%** |
| `switch.loopback.first_timeline` | 151 ms | **68 ms** | **-55%** |
| `switch.loopback.switch_complete` | 449 ms | **399 ms** | **-11%** |
| `switch.cellular.switch_rows` | 35 ms | **26 ms** | **-26%** |
| `switch.cellular.first_timeline` | 670 ms | **570 ms** | **-15% (-100 ms)** |
| `switch.cellular.switch_complete` | 670 ms | **571 ms** | **-15% (-99 ms)** |
| `long.loopback.switch_rows` | 197 ms | **138 ms** | **-30% (-59 ms)** |
| `long.loopback.first_timeline` | 218 ms | **165 ms** | **-24% (-53 ms)** |
| `long.cellular.switch_rows` | 682 ms | **528 ms** | **-23% (-154 ms)** |
| `long.cellular.first_timeline` | 686 ms | **548 ms** | **-20% (-138 ms)** |
| `long.cellular.switch_complete` | 686 ms | **548 ms** | **-20% (-138 ms)** |
| `fault.flapping.switch_rows` | 36 ms | **31 ms** | **-14%** |
| `fault.flapping.first_timeline` | 200 ms | **117 ms** | **-42% (-83 ms)** |
| `fault.flapping.switch_complete` | 490 ms | **432 ms** | **-12% (-58 ms)** |

### Smoothness & motion suite (`PerformanceSmoothnessTests/testSwitchUnderFlapping`, 2 iterations)

| Metric | Baseline (`20261205T223251Z`) | Final (`20261206T030516Z`) | Delta |
| --- | ---: | ---: | ---: |
| `stalls_100` | 10 | **0** | **-100%** |
| `max_stall` | 138 ms | **82 ms** | **-41%** |
| `switch_rows` | 35 ms | **24 ms** | **-31%** |
| `first_timeline` | 183 ms | **84 ms** | **-54%** |
| `switch_complete` | 474 ms | **399 ms** | **-16%** |
| `hitch_ratio` | 201.8 ms/s | **186.5 ms/s** | **-8%** |
| `dropped_frames` | 411 | **382** | **-7%** |
| `motion_findings` | 0 | **0** | 0 |

## Experiment Log

1. **Exp 1 — Keep `TranscriptListViewController` mounted in place (KEPT)**
   - Removed `.id(transcriptIdentity)` from `SessionTranscriptView`; passed `TranscriptIdentity(serverID:visit:sessionID:)` into `TranscriptListViewController.Configuration` and `navigationID` into `TimedRunEvent`.
   - Reset scroll/motion/keyboard state in `resetForSessionChange()` and swapped snapshots via `applySnapshotUsingReloadData(snapshot)` on initial session switches.
   - **Impact:** Eliminated 100% of >=100 ms stalls (`stalls_100`: 10 -> 0), cut `max_stall` 138 -> 78 ms and `first_timeline` 183 -> 118 ms.
   - **Side effect spotted:** Resident memory rose +7–11 MB because reused `UICollectionViewCell`s kept prior `UIHostingConfiguration` backing stores (solved in Exp 6 + Exp 9).

2. **Exp 2 — Remove duplicate press-up refresh, unblock `.task` open refresh, fast `CachedTranscriptSnapshots.touch` (KEPT)**
   - Stopped `DrawerRowInteraction` from firing a duplicate `drawerRowPressed` on quick tap-up.
   - Allowed `SessionFeature.task` to start `.refreshRequested(.open)` concurrently with `releaseDictationHold(.left)` when `!inheritsLiveWork`.
   - Avoided O(16 × 30) deep `Equatable` comparisons in `CachedTranscriptSnapshots.touch`.
   - **Impact:** `cached_switch` 33 -> 29 ms, `uncached_switch_rtt0` 156 -> 133 ms, `pre_frame_requests` 3 -> 2.

3. **Exp 3 — Defer `POST /view` & prefetch on uncached opens, `@concurrent` refresh, guard idle `@State`/`@Observable` resets (PARTIALLY KEPT)**
   - Deferred `POST /view` (`SessionFeature.State.awaitsInitialViewReceipt`) and speculative `prefetchTranscripts` until `firstContentFrameRendered`.
   - Moved `SessionFeature.authoritativeRefresh` body onto `@concurrent`.
   - Guarded idle `@Observable` class resets (`ComposerMorph`, `RecentPhotoPeek`, `PhotoFlight`, `InlinePhotoSelection`, `OnePickerController`) on session switches.
   - **Impact:** `pre_frame_requests` 2 -> 1 (-67% vs baseline), `resume_rtt0_data` 49 -> 32 ms.
   - **Dead end discarded:** Marking `HomeFeature.selectedTranscript` `@concurrent` with `.run(priority: .userInitiated)` added a main-actor hop and slipped `transcript_request` from 41 -> 87 ms (`uncached_switch_rtt180` 422 -> 466 ms); reverted in Exp 4.

4. **Exp 4 — Collapse uncached drawer-close + detail-swap frames (KEPT)**
   - Opened `sessionDetail` synchronously inside `sessionTapped` (eliminating the extra `.sessionNavigationReady` hop).
   - **Impact:** `uncached_switch_rtt0` 132 -> 107 ms.

5. **Exp 5 — `nonisolated static` `Effect.run` factories (DISCARDED)**
   - Hypothesis: `defaultIsolation: .mainActor` caused `Effect.run` closures to hop to `@MainActor` before starting network I/O.
   - **Falsified:** `selected_transcript_effect_started` remained at 64–71 ms after `session_tap`, proving TCA's `Effect.run` itself schedules its `Task` on `@MainActor` behind the active frame's `CATransaction` commit. Reverted.

6. **Exp 6 — `OpenCodeClient.beginTranscript` preflight + visible-cell backing-store flush (KEPT)**
   - Added `OpenCodeClient.beginTranscript` / `PreflightTranscript` (matching `DictationClient.begin`, returning `nil` in `testValue`) to start foreground `GET /message` on a background `Task` immediately inside the reducer before `Effect.run` waits behind Frame 1.
   - Cleared `cell.contentConfiguration = nil` on visible cells during `resetForSessionChange()`.
   - **Impact:** `transcript_request` moved from 68 ms -> **3 ms** after `session_tap`; `cached_switch` 29 -> 24 ms; `memory_9_sessions_footprint` 78.2 -> 67.8 MB; `uncached_switch_rtt500` 747 -> 714 ms.

7. **Exp 7 — Synchronous completed-preflight adoption + parallel `getSession` in refresh preflight (KEPT)**
   - Stored decoded `PreflightTranscript.Outcome` atomically behind a `Mutex` so `sessionTapped` adopts already-decoded fast responses synchronously (skipping the loading spinner and an entire round-trip frame).
   - Started `requestGetSession` concurrently inside `startPreflightTranscript(..., includeSession: true)` for `SessionFeature.authoritativeRefresh`.
   - **Impact:** `uncached_switch_rtt0` 103 -> **58 ms**, `uncached_switch_rtt180` 449 -> **362 ms**, `resume_rtt0_data` 38 -> **18 ms**.
   - **Bug exposed & fixed in Exp 8:** Synchronous adoption cleared `initialTranscriptRequestIsExternal` before `SessionView.task` ran, causing `.task` to fire a duplicate `.refreshRequested(.open)`.

8. **Exp 8 — Fix `.task` freshness guard, adopt in-flight drawer-open/press reads, VSync-defer `firstContentFrameRendered` (KEPT)**
   - Guarded `SessionFeature.task` and `HomeFeature.task` on `!initialTranscriptIsFresh`.
   - Promoted in-flight zero-delay `sessionDrawerArrived` / `drawerRowPressed` reads (`backgroundTranscriptReads`) into `selectedTranscriptFetch` on uncached tap instead of cancelling and restarting the same GET (while dropping stale uncached reads on live SSE events or snapshot changes).
   - Scheduled `.firstContentFrameRendered` via one-shot `DisplayLinkTarget.link` so post-first-frame chrome/model/family/prefetch work runs on Frame 2 after Frame 1 commits to Core Animation.
   - **Impact:** `smooth.switch.flapping.first_timeline` 116 -> **85 ms**, `max_stall` 80 -> **70 ms**, `uncached_switch_rtt0` **57 ms**, zero duplicate open requests.

9. **Exp 9 — Full reuse-pool cell flush, `isTranscriptLoading` observation short-circuit, Carbon High review & simplify polish (KEPT)**
   - Flushed `contentConfiguration`, `emptyRow`, and morph masks across all `collectionView.subviews` cells in `resetForSessionChange()` (eliminating the remaining `testSwitchSessions` physical memory delta: 69.1 -> **65.0 MB**, 0 regressions flagged).
   - Short-circuited `!initialTranscriptIsFresh && items.isEmpty` ahead of `refresh` / `nextRefreshID` in `SessionFeature.State.isTranscriptLoading` so cached switches never invalidate views when `.open` refresh starts while streaming deltas still never invalidate chrome.
   - Applied all Carbon High Review & Simplify findings (0 findings on final sign-off): `SelectedTranscriptFetch` owns `preflight` + `cancelSelectedTranscriptFetch()`, `sessionChangeGeneration` scopes every deferred main-queue callback in `TranscriptListViewController`, `TranscriptIdentity` uses `serverID` + `visit`, `startPreflightTranscript` cancels `requestGetSession` immediately on transcript error, and `resetForSessionChange()` lands keyboard moves and resets offset via `moveOffset(to:)`.

## Guardrail Tests & Verification

- **New unit tests (`OpenCodeTests/SessionSwitchTests.swift`):** deferred `POST /view` until `firstContentFrameRendered`, synchronous preflight adoption skipping duplicate `.task` open refresh, adopting in-flight `drawerRowPressed` read without cancelling it, `CachedTranscriptSnapshots.touch` change detection, non-blocking `.task` open refresh while dictation hold release suspends, and `isTranscriptLoading` observation isolation.
- **Static & motion checks:** `scripts/ensure-project.sh`, `python3 scripts/correct-check.py`, `python3 scripts/test-plans.py --check`, `bun scripts/motion-check.ts --changed --strict` all passed with 0 findings.
