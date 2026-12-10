# Heavy-Session Autoresearch Log (2026-12-08)

Branch: `perf/heavy-sessions` (base `058624a53`).
Hardware: single pinned `Mac16,11` (M4 Pro simulator) for all runs.
Benchmark suite: [`OpenCodeTests/HeavySessionBenchmarkTests.swift`](../OpenCodeTests/HeavySessionBenchmarkTests.swift) (Debug `OpenCodeTests`, gated behind `OPENCODE_RUN_HEAVY_BENCH=1`, 1 warmup + 7 measured runs via `ContinuousClock`, median ± MAD).
Raw ledger: [`perf/heavy-session-results.jsonl`](heavy-session-results.jsonl).

## Fixture Shapes

| Shape | Messages | Raw JSON | Composition |
| --- | ---: | ---: | --- |
| `tool-heavy-session` | 50 | ~1.00 MB (994,918 B baseline) | ~96% `tool:execute`, ~1.4% `reasoning`, ~0.6% text, 4 inline JPEG base64 images |
| `text-reasoning-session` | 50 | ~0.92 MB (920,676 B baseline) | ~74% `tool:execute` (multi-chunk 14–16 KB + depth-4 nested metadata), ~22% `reasoning`, 0 images |
| `inline-image-session` | 50 | ~2.07 MB (2,072,884 B baseline) | 2 giant >500 KB `tool:execute` parts with inline JPEG base64 + 23 multi-chunk tool calls |

*(Note: `scripts/gauntlet-fixture.py:1460` already pairs `send_tap` → `prompt_admitted` into `action: "send"`. `scripts/perf-report.py` leaves `send` out of `EXPECTED`; left untouched to avoid perturbing existing nightly partition completeness.)*

## Baseline → Exp 1 → Exp 2 → Exp 3

All latencies are **median (± MAD)** in milliseconds; lower is better except `disk_cache_retained_count` (out of 16 entries, higher is better).

| Metric | Baseline | Exp 1 | Exp 2 | Exp 3 Final | Base → Final Δ |
| --- | ---: | ---: | ---: | ---: | ---: |
| `markdown_cached_blocks_ms` | 1,208.956 (±18.995) | **2.412** (±0.012) | 2.397 (±0.010) | **2.489** (±0.067) | **-99.8% (486× faster)** |
| `equatable_16_sessions_ms` | 104.330 (±0.449) | **30.314** (±0.098) | 29.481 (±0.211) | **30.508** (±0.102) | **-70.8% (3.4× faster)** |
| `equatable_items_pair_ms` | 2.728 (±0.050) | **0.909** (±0.008) | 0.873 (±0.001) | **0.916** (±0.015) | **-66.4% (3.0× faster)** |
| `decode_heavy_cold_ms` | 36.389 (±0.161) | **21.474** (±0.402) | 21.023 (±0.500) | **21.110** (±0.068) | **-42.0% (1.7× faster)** |
| `decode_heavy_repeat_ms` | 15.237 (±0.247) | 15.402 (±0.141) | 14.647 (±0.303) | **14.331** (±0.169) | **-6.0%** |
| `timestamps_unanswered_10ticks_ms` | 2.410 (±0.004) | 2.760 (±0.033) | **0.146** (±0.010) | **0.147** (±0.005) | **-93.9% (16.4× faster)** |
| `entry_id_tail_lookup_ms` | 12.517 (±0.015) | 13.450 (±0.154) | **0.310** (±0.006) | **0.322** (±0.002) | **-97.4% (38.9× faster)** |
| `projection_tail_append_ms` | 1.837 (±0.003) | 2.088 (±0.021) | **1.523** (±0.006) | **1.652** (±0.030) | **-10.1%** |
| `disk_cache_retained_count` (of 16) | 3 | 3 | 3 | **15** | **+400% (5× retained)** |
| `disk_cache_encoded_kb` | 3,401 KB | 3,401 KB | 3,401 KB | 3,410 KB | +0.3% (12 more sessions in same budget) |
| `disk_cache_unbounded_kb` | 5,690 KB | 5,690 KB | 5,690 KB | **4,730 KB** | **-16.9% (-960 KB)** |
| `tool_bounds_retained_kb` | 1,505 KB | 1,505 KB | 1,505 KB | **989 KB** | **-34.3% (-516 KB)** |
| `disk_cache_reencode_1_dirty_ms` | 14.342 (±0.113) | 16.092 (±0.353) | 15.616 (±0.268) | **1.772** (±0.077) | **-87.6% (8.1× faster)** |
| `disk_cache_encode_ms` (cold all-new) | 14.357 (±0.061) | 16.096 (±0.152) | 15.415 (±0.317) | 17.374 (±0.042) | +21.0% *(encodes 15 retained vs stopping at 3)* |
| Total benchmark wall time | 11.705 s | 1.287 s | 1.139 s | **1.022 s** | **-91.3% (11.5× faster)** |

## Experiment Decisions

### Exp 0 — Baseline (`kept`)
- Added deterministic `OpenCodeTests/HeavySessionBenchmarkTests.swift` covering `tool-heavy-session`, `text-reasoning-session`, and `inline-image-session` shapes plus cache, projection, timestamp, and Markdown fast paths.
- Ran `markdown_cached_blocks_ms` with `experimentalFeatures = .liveValue` and an isolated `UserDefaults` suite so PR `#424`’s transient `@Shared` lock/KVO churn is faithfully measured.

### Exp 1 — Kill PR `#424` `@Shared` KVO Churn & `O(N · bytes)` `Equatable` Sweeps (`kept`)
- `OpenCode/Settings/ExperimentalFeatures.swift`: backed `liveValue` with an in-memory `Mutex` cache keyed by `ObjectIdentifier(defaults)` + weak identity guard + monotonic `generation` counter bumped on `UserDefaults.didChangeNotification` (prevents stale unlocked reads from writing back after invalidation), using `object(forKey:) as? Bool ?? false` to match `@Shared(.appStorage)` semantics (`#if APP_STORE` and `labEnabled` unchanged).
- `OpenCode/Transcript/OpenCodeMarkdownBlock.swift`, `MarkdownStream.swift`, `MarkdownStreamClient.swift`: added fast UTF-8 `mayContainMermaid(_:)` precheck and lazy `nativeMermaidEnabled()` evaluation so non-Mermaid documents never consult `ExperimentalFeatures` or split stream cache entries.
- `OpenCode/Server/OpenCodeTranscriptItem.swift` & `OpenCodeToolCall.swift`: added lazy SHA-256 content-digest boxes with `didSet` reset on mutation, pointer/COW identity fast paths, cheap scalar ordering, canonical UTF-8 encoding (`-0.0 == +0.0`, `NaN` fallback, non-ASCII Unicode NFC/NFD fallback), and explicit `CodingKeys`/`init` so `Codable` wire format is untouched.
- `OpenCode/Drawer/HomeFeature+Drawer.swift`: removed redundant `publishTranscript` / `persistTranscriptCache` in `.selectedTranscriptResponse` (now runs once on `.acceptedTranscriptUpdated` with reconciled `state.cacheableItems`). Updated 3 exhaustive `TestStore` assertions (`HomeFeatureTests`, `SelectedTranscriptCancellationTests`, `PairingOpensDrawerAppTests`).
- `OpenCode/Core/SharedKeys.swift` & `OpenCode/Drawer/HomeFeature+TranscriptState.swift`: returned `@discardableResult Bool` (`didChange`) from `CachedTranscriptSnapshots.upsertEntries` instead of comparing `updated != cachedTranscriptSnapshots` across all 16 sessions; hoisted `pinnedSessionKeys` and `server.persistenceID` out of the `for session in sessions` loop (cutting `equatable_16_sessions_ms` from 106.7 ms → 30.3 ms).
- `OpenCode/Transcript/TranscriptListViewController+Snapshots.swift`: collapsed repeated `MessageRow ==` / `userRuns ==` filters into one single-pass loop per snapshot apply.

### Exp 2 — Send Tap Fast-Path (`kept`)
- `OpenCode/Transcript/TranscriptTimeStamps.swift`: floored `nowBucket` to whole seconds (matching `ProjectionCache.StampInputs.clock`) and added a zero-allocation cache-hit check before allocating `itemIDs`/`promptIDs` arrays (**16.4× faster**).
- `OpenCode/Session/SessionFeature+Send.swift` & `SessionFeature+Outbox.swift`: replaced `state.visibleItems.first?.id` with existing zero-allocation `state.firstVisibleItemID`.
- `OpenCode/Transcript/TranscriptEntry.swift`: switched `entryID(containing:in:)` to `.last(where:)` so tail lookups are `O(1)` (**38.9× faster**).
- `OpenCode/Session/SessionTranscriptView.swift`: reordered `ProjectionCache.StructuralInputs.==` with cheap scalars and `itemsRevision` ahead of `visibleItems`, and added an exact `O(1)` tail-append fast path for single `.userText` sends (idle→running and running-after-user). Verified exact equality with cold rebuild.
- **Left untouched:** `canEditMessage` (already masked out before `scheduleIdleRepaint` at `TranscriptListViewController+Snapshots.swift:151-152`), and `afterScreenUpdates: true` in `SentImageFlight.swift:360` & `ComposerSendTransition.swift:95` (newly mounted `UIHostingConfiguration` cells have not yet committed to Core Animation; flipping to `false` without a live visual alternative risks blank snapshots and breaks PR `#462`).

### Exp 3 — Disk Cache Retention, Memoized Encoding, `OpenCodeToolBounds`, & Inline Media Guards (`kept`, 1 sub-change `discarded`)
- `OpenCode/Core/SharedKeys.swift` (`encodedForPersistence()`): changed `else { break }` → `else { continue }` so 1–2 oversized sessions never drop all remaining smaller sessions (**3/16 → 15/16 retained** in 3,410 KB).
- `OpenCode/Core/CachedTranscriptEncodingCache.swift` (extracted to keep `SharedKeys.swift` below its 1,200-line ratchet): added weak ABA-safe `EncodingToken` per `Entry` (`didSet` resets on any mutation) backed by an 8 MB bounded LRU cache with `MemoryWarningObserver`, always encoding with default `JSONEncoder` and memoizing oversized (`> maximumBytes`) entries as zero-byte `.tooLarge(byteCount:)` sentinels (**14.34 ms → 1.77 ms** on 1-dirty-session re-encode, **8.1× faster**). Also short-circuits `Entry.==` on identical `encodingToken`.
- `OpenCode/Server/OpenCodeToolCall.swift` (`OpenCodeToolBounds`): added total output budget across multi-chunk `output: [String]` (`totalOutputLimit = 20_000`, `maxOutputChunks = 32`; single-chunk behavior unchanged) plus `metadata` recursion depth (`metadataDepthLimit = 4`) and total byte cap (`metadataByteLimit = 32_768`), copying essential identity/scalar keys (`shellID`, `sessionID`, `jobID`, `title`, `name`, `exit`, `status`) whole (up to `textLimit`) outside the shared budget so large `answers` or diffs can never starve them (**-34.3% / -516 KB** retained tool memory).
- `OpenCode/Server/OpenCodeTranscriptItem.swift`: added `uri.utf8.count <= 128` guard in `OpenCodeMediaReference.hash(from:)` and UTF-8 `'['`…`']'` precheck in `unavailablePlaceholder(from:)` before `trimmingCharacters`.
- `OpenCode/Server/OpenCodeClient+Transcript.swift`: skipped `ParsedMessageCache` + raw `hashValue` for messages with uncacheable inline binary payloads (`hasUncacheableInlinePayload`); decoded inline `data:image/...;base64,` directly from contiguous UTF-8 slice via zero-copy `Data(bytesNoCopy:)` without `String(encoded)` copy, scanning `uri.utf8.prefix(1_024)` for `,` so long header parameters (`name=…`) still decode.
- **Discarded sub-change (`fastCacheKey`):** A ~85-line manual raw-UTF-8 `Hasher` for assistant `MessagePayload` produced **0 ms gain** (`14.647 ms → 14.736 ms`, vs **14.331 ms** after removal) because `JSONDecoder` dominates repeat decode. Removed to avoid future `MessagePayload` field-drift risk.
- **Preserved contracts:** `ParsedMessageCache` continues rejecting inline image bytes and >64 KB pasted files (`ParsedMessageCacheTests.inlineImagesAreNeverKept` / `largePastedFilesAreNeverKept`). `touchCachedTranscript` continues updating `lastAccessedAt` on open (`TranscriptCachePersistenceTests`, `HomeWriteAmplificationTests`, `SessionSwitchTests`), while per-entry encoding memoization keeps 1-entry touch rewrites ~8× cheaper.

### Review Follow-Up Hardening
- Gated `testHeavySessionBenchmarks()` behind `OPENCODE_RUN_HEAVY_BENCH=1` while keeping `testFastEqualityAndToolBoundsAndEncodingCacheInvariants()` always enabled in routine unit runs.
- Added generation counter + `object(forKey:) as? Bool` matching `@Shared(.appStorage)` in `ExperimentalFeaturesCache`.
- Memoized oversized `> maximumBytes` disk cache entries as `.tooLarge(byteCount:)` sentinels and removed caller-supplied `JSONEncoder` parameter variance.
- Preserved essential identity metadata keys outside `metadataByteLimit` so large `answers` arrays cannot truncate them.
- Raised data-URI header comma scan cap from 128 B to 1,024 B.

## Deferred Follow-Ups

- **Exp 4 (Client Refetch & Layout):** Coalescing redundant post-send `limit=30` refetches (`inbox.delivered` / `executionStarted` / `waitForIdle`), eliminating `limit=8` full-message `contextUsage` fetch, bottom-first initial transcript layout (skipping `topY` pass), and gating drawer prefetches / `drawerHost.rootView` updates during close springs.
- **Exp 5 (Structural Media & Server):** Spilling inline `OpenCodeImageAttachment.data` to content-addressed blob storage (`media:<sha256>`), server `?view=transcript` summary projection (omitting `reasoning` & collapsing raw tool outputs), and `ETag` / `304` delta revalidation.
- **Send Flight Snapshots:** Exploring a non-blocking replacement for `afterScreenUpdates: true` (`SentImageFlight.swift:360`, `ComposerSendTransition.swift:95`) with on-device visual verification.