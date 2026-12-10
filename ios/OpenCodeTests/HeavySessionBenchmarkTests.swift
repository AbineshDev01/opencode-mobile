import ComposableArchitecture
import Foundation
import XCTest
@testable import OpenCode

/// Deterministic heavy-session CPU & cache benchmarks modeled on realistic
/// Code Mode sessions (`tool-heavy-session`, `text-reasoning-session`, `inline-image-session`).
/// One warmup + 7 measured samples; prints median, MAD, and `METRIC name=value`.
/// Run with `TEST_RUNNER_OPENCODE_RUN_HEAVY_BENCH=1` (skipped in routine unit runs).
nonisolated final class HeavySessionBenchmarkTests: XCTestCase {
  private static let baseTime = Date(timeIntervalSince1970: 1_765_000_000)
  private static let warmupRuns = 1
  private static let measuredRuns = 7

  func testHeavySessionBenchmarks() async throws {
    try XCTSkipUnless(
      ProcessInfo.processInfo.environment["OPENCODE_RUN_HEAVY_BENCH"] == "1",
      "Set OPENCODE_RUN_HEAVY_BENCH=1 to run the multi-MB heavy-session benchmark"
    )
    let fixtures = try Self.makeFixtures()
    XCTAssertTrue((900_000...1_150_000).contains(fixtures.toolHeavyJSON.count), "tool-heavy-session JSON size: \(fixtures.toolHeavyJSON.count)")
    XCTAssertTrue((850_000...1_050_000).contains(fixtures.textReasoningJSON.count), "text-reasoning-session JSON size: \(fixtures.textReasoningJSON.count)")
    XCTAssertTrue((1_950_000...2_350_000).contains(fixtures.inlineImageJSON.count), "inline-image-session JSON size: \(fixtures.inlineImageJSON.count)")

    print("METRIC tool_heavy_payload_bytes=\(fixtures.toolHeavyJSON.count)")
    print("METRIC text_reasoning_payload_bytes=\(fixtures.textReasoningJSON.count)")
    print("METRIC inline_image_payload_bytes=\(fixtures.inlineImageJSON.count)")

    let suiteName = "heavy-bench-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }

    // 1. Cold decode + transcript mapping of 50-msg text-reasoning-session + inline-image-session.
    var lastDecodedCount = 0
    Self.measure("decode_heavy_cold_ms") {
      OpenCodeClient.clearParsedMessages()
      OpenCodeMarkdownBlock.InlineCache.shared.clear()
      let tr = try! OpenCodeClient.decodeTranscriptPage(fixtures.textReasoningJSON).items
      let img = try! OpenCodeClient.decodeTranscriptPage(fixtures.inlineImageJSON).items
      lastDecodedCount = tr.count + img.count
      return lastDecodedCount
    }
    XCTAssertGreaterThan(lastDecodedCount, 80)

    // 2. Repeat decode exercising ParsedMessageCache (warmed once before loop).
    OpenCodeClient.clearParsedMessages()
    let textReasoningA = try OpenCodeClient.decodeTranscriptPage(fixtures.textReasoningJSON).items
    let inlineImageA = try OpenCodeClient.decodeTranscriptPage(fixtures.inlineImageJSON).items
    let toolHeavyA = try OpenCodeClient.decodeTranscriptPage(fixtures.toolHeavyJSON).items
    Self.measure("decode_heavy_repeat_ms") {
      let tr = try! OpenCodeClient.decodeTranscriptPage(fixtures.textReasoningJSON).items
      let img = try! OpenCodeClient.decodeTranscriptPage(fixtures.inlineImageJSON).items
      return tr.count + img.count
    }

    // Report retained tool text/metadata bytes after OpenCodeToolBounds.
    let retainedBytes = Self.toolRetainedBytes(in: textReasoningA) + Self.toolRetainedBytes(in: inlineImageA)
    print("METRIC tool_bounds_retained_kb=\(retainedBytes / 1024)")

    // Build independent freshly decoded copies (no shared Swift COW backing buffers).
    OpenCodeClient.clearParsedMessages()
    let textReasoningB = try OpenCodeClient.decodeTranscriptPage(fixtures.textReasoningJSON).items
    let inlineImageB = try OpenCodeClient.decodeTranscriptPage(fixtures.inlineImageJSON).items
    let toolHeavyB = try OpenCodeClient.decodeTranscriptPage(fixtures.toolHeavyJSON).items
    XCTAssertEqual(textReasoningA, textReasoningB)
    XCTAssertEqual(inlineImageA, inlineImageB)
    XCTAssertEqual(toolHeavyA, toolHeavyB)

    // 3. Direct deep Equatable across independently decoded heavy item arrays.
    Self.measure("equatable_items_pair_ms") {
      var equalCount = 0
      for _ in 0..<10 {
        if textReasoningA == textReasoningB { equalCount += 1 }
        if inlineImageA == inlineImageB { equalCount += 1 }
        if toolHeavyA == toolHeavyB { equalCount += 1 }
      }
      return equalCount
    }

    // 4. Upsert + equality check across 16 heavy cached sessions (HomeFeature.persistTranscriptCache path).
    await Self.runMainActorEquatable16Benchmark(
      textReasoningA: textReasoningA, textReasoningB: textReasoningB,
      inlineImageA: inlineImageA, inlineImageB: inlineImageB,
      toolHeavyA: toolHeavyA, toolHeavyB: toolHeavyB
    )

    // 5. Disk cache persistence across 16 realistic heavy sessions exceeding the 4 MB cap.
    let pageLimit = await MainActor.run { SessionFeature.initialFetchLimit }
    let diskSnapshots = Self.makeDiskSnapshots(
      toolHeavy: toolHeavyA, textReasoning: textReasoningA, inlineImage: inlineImageA, pageLimit: pageLimit
    )
    let rawSum = Self.unboundedEntryBytes(of: diskSnapshots)
    XCTAssertGreaterThan(rawSum, CachedTranscriptSnapshots.maximumBytes, "Expected >4 MB cap across 16 entries, got \(rawSum)")
    print("METRIC disk_cache_unbounded_kb=\(rawSum / 1024)")

    var retainedCount = 0
    var encodedBytes = 0
    Self.measure("disk_cache_encode_ms") {
      // Fresh copy of entries each run so cold encode is measured fairly.
      let fresh = Self.makeDiskSnapshots(
        toolHeavy: toolHeavyA, textReasoning: textReasoningA, inlineImage: inlineImageA, pageLimit: pageLimit
      )
      let data = fresh.encodedForPersistence()!
      encodedBytes = data.count
      return data.count
    }
    if let sampleData = diskSnapshots.encodedForPersistence(),
       let decoded = try? JSONDecoder().decode(CachedTranscriptSnapshots.self, from: sampleData) {
      retainedCount = decoded.entries.count
    }
    print("METRIC disk_cache_retained_count=\(retainedCount)")
    print("METRIC disk_cache_encoded_kb=\(encodedBytes / 1024)")

    // 5b. Repeat disk encode after dirtying 1 of 16 entries (exercises per-entry memoization).
    let warmSnapshots = Self.makeDiskSnapshots(
      toolHeavy: toolHeavyA, textReasoning: textReasoningA, inlineImage: inlineImageA, pageLimit: pageLimit
    )
    _ = warmSnapshots.encodedForPersistence()
    var dirtyStep = 0
    Self.measure("disk_cache_reencode_1_dirty_ms") {
      dirtyStep += 1
      var mutated = warmSnapshots
      if !mutated.entries.isEmpty {
        mutated.entries[0].updatedAt = Self.baseTime.addingTimeInterval(Double(dirtyStep))
        mutated.entries[0].items.append(.userText(id: "msg_dirty_\(dirtyStep)", text: "Update \(dirtyStep)"))
      }
      return mutated.encodedForPersistence()!.count
    }

    // 6. 500 repeated MarkdownStreamStore + OpenCodeMarkdownBlock.blocks calls under live ExperimentalFeatures.
    let streamStore = MarkdownStreamStore()
    let sampleDocs: [(String, String)] = (0..<10).map { i in
      let doc = """
      ### Result \(i)

      Updated `OpenCode/Session/SessionFeature.swift` with **fast equality** and checked [notes](docs/performance.md).

      ```swift
      func step\(i)(_ value: Int) -> Int { value &+ \(i) }
      ```
      """
      return ("part_\(i)", doc)
    }
    withDependencies {
      $0.experimentalFeatures = .liveValue
      $0.defaultAppStorage = defaults
    } operation: {
      for (id, doc) in sampleDocs {
        _ = streamStore.blocks(partID: id, text: doc, streaming: false)
      }
      Self.measure("markdown_cached_blocks_ms") {
        var total = 0
        for i in 0..<500 {
          let (id, doc) = sampleDocs[i % sampleDocs.count]
          total += streamStore.blocks(partID: id, text: doc, streaming: false).count
          if i.isMultiple(of: 10) {
            total += OpenCodeMarkdownBlock.blocks(from: doc).count
          }
        }
        return total
      }
    }

    // 7. Projection tail append of 1 optimistic user message on a 60-msg heavy session.
    let session60 = Array((textReasoningA + toolHeavyA).prefix(60))
    await Self.runMainActorProjectionTailAppendBenchmark(session60: session60)

    // 8. 10 rapid 8.3 ms frame ticks calling TranscriptTimeStamps while tail is an unanswered user prompt.
    let unansweredTail = session60 + [.userText(id: "msg_E621E1F8C36C495A93FC0C247A3E6E5F", text: "Ship it")]
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(identifier: "America/Los_Angeles")!
    let locale = Locale(identifier: "en_US")
    Self.measure("timestamps_unanswered_10ticks_ms") {
      var count = 0
      for tick in 0..<10 {
        let tickDate = Self.baseTime.addingTimeInterval(Double(tick) * 0.0083)
        count += TranscriptTimeStamps.stamps(in: unansweredTail, sentNow: true, now: tickDate, calendar: cal, locale: locale).count
      }
      return count
    }

    // 9. Tail entryID lookup across 60-msg heavy session.
    let entries60 = TranscriptEntry.build(from: unansweredTail, isRunning: true)
    let tailID = unansweredTail.last!.id
    Self.measure("entry_id_tail_lookup_ms") {
      var hits = 0
      for _ in 0..<500 {
        if TranscriptEntry.entryID(containing: tailID, in: entries60) != nil { hits += 1 }
      }
      return hits
    }

    fflush(stdout)
  }

  /// Always-enabled unit test pinning fast equality, tool bounds, oversized entry
  /// sentinel memoization, long data-URI headers, and ExperimentalFeatures race safety.
  func testFastEqualityAndToolBoundsAndEncodingCacheInvariants() throws {
    // 1. OpenCodeImageAttachment equality & mutation invalidation.
    let bytesA = Data((0..<2048).map { UInt8($0 & 0xFF) })
    let bytesB = Data((0..<2048).map { UInt8($0 & 0xFF) })
    var img1 = OpenCodeImageAttachment(id: "img", data: bytesA)
    let img2 = OpenCodeImageAttachment(id: "img", data: bytesB)
    XCTAssertEqual(img1, img2)
    img1.data[1024] ^= 0xFF
    XCTAssertNotEqual(img1, img2)

    // 2. OpenCodeToolCall equality: mutation, Unicode NFC/NFD, -0.0 == +0.0, NaN != NaN.
    var callA = OpenCodeToolCall(
      callID: "c1", name: "execute", status: .completed,
      input: .object(["z": .number(-0.0), "a": .string("caf\u{00E9}")]),
      output: ["ok"], error: nil, metadata: ["k": .string("v")]
    )
    let callB = OpenCodeToolCall(
      callID: "c1", name: "execute", status: .completed,
      input: .object(["a": .string("cafe\u{0301}"), "z": .number(0.0)]),
      output: ["ok"], error: nil, metadata: ["k": .string("v")]
    )
    XCTAssertEqual(callA, callB)
    callA.output = ["changed"]
    XCTAssertNotEqual(callA, callB)
    callA.output = ["ok"]
    XCTAssertEqual(callA, callB)
    callA.metadata["extra"] = .bool(true)
    XCTAssertNotEqual(callA, callB)

    let nanCall = OpenCodeToolCall(
      callID: "c2", name: "execute", status: .completed,
      input: .number(.nan), output: [], error: nil, metadata: [:]
    )
    let nanCopy = OpenCodeToolCall(
      callID: "c2", name: "execute", status: .completed,
      input: .number(.nan), output: [], error: nil, metadata: [:]
    )
    XCTAssertNotEqual(nanCall, nanCopy)

    // 3. OpenCodeToolBounds multi-chunk total cap + essential identity keys preserved
    //    whole even when `answers` and sibling blobs exceed metadataByteLimit (S2).
    let chunks = (0..<5).map { _ in String(repeating: "x", count: 8_000) }
    let boundedOut = OpenCodeToolBounds.output(chunks)
    let totalOutBytes = boundedOut.reduce(0) { $0 + $1.utf8.count }
    XCTAssertLessThan(totalOutBytes, 21_000)
    XCTAssertTrue(boundedOut.last?.contains("truncated") == true)

    let huge = String(repeating: "a", count: 19_000)
    let hugeAnswers = OpenCodeJSONValue.array((0..<4).map { _ in .string(String(repeating: "r", count: 15_000)) })
    let deepMeta: [String: OpenCodeJSONValue] = [
      "answers": hugeAnswers,
      "a_blob": .string(huge),
      "b_blob": .string(huge),
      "sessionID": .string("ses_keep"),
      "shellID": .string("sh_keep"),
      "jobID": .string("job_keep"),
      "title": .string("kept title"),
      "name": .string("kept-name"),
      "exit": .number(0),
      "status": .string("completed"),
      "deep": .object(["l1": .object(["l2": .object(["l3": .object(["l4": .object(["l5": .string("leaf")])])])])]),
    ]
    let boundedMeta = OpenCodeToolBounds.metadata(deepMeta)
    XCTAssertEqual(boundedMeta["sessionID"], .string("ses_keep"))
    XCTAssertEqual(boundedMeta["shellID"], .string("sh_keep"))
    XCTAssertEqual(boundedMeta["jobID"], .string("job_keep"))
    XCTAssertEqual(boundedMeta["title"], .string("kept title"))
    XCTAssertEqual(boundedMeta["name"], .string("kept-name"))
    XCTAssertEqual(boundedMeta["exit"], .number(0))
    XCTAssertEqual(boundedMeta["status"], .string("completed"))
    XCTAssertNotNil(boundedMeta["answers"])

    // 4. Entry encoding cache invalidates on field mutation, skips oversized entries via
    //    continue, and memoizes oversized entries as `.tooLarge` sentinels (S1).
    var entry = CachedTranscriptSnapshots.Entry(
      serverID: "s", sessionID: "ses_1", updatedAt: Self.baseTime,
      items: [.userText(id: "u1", text: "first")]
    )
    let snap1 = CachedTranscriptSnapshots(entries: [entry])
    let data1 = try XCTUnwrap(snap1.encodedForPersistence())
    entry.items = [.userText(id: "u1", text: "second")]
    let snap2 = CachedTranscriptSnapshots(entries: [entry])
    let data2 = try XCTUnwrap(snap2.encodedForPersistence())
    let decoded1 = try JSONDecoder().decode(CachedTranscriptSnapshots.self, from: data1)
    let decoded2 = try JSONDecoder().decode(CachedTranscriptSnapshots.self, from: data2)
    XCTAssertEqual(decoded1.entries.first?.items, [.userText(id: "u1", text: "first")])
    XCTAssertEqual(decoded2.entries.first?.items, [.userText(id: "u1", text: "second")])

    let encodeCalls = LockIsolated(0)
    let isolatedCache = CachedTranscriptSnapshots.EntryEncodingCache(
      notificationCenter: NotificationCenter(),
      encode: { item in
        encodeCalls.withValue { $0 += 1 }
        return try? JSONEncoder().encode(item)
      }
    )
    var hugeEntry = CachedTranscriptSnapshots.Entry(
      serverID: "s", sessionID: "giant", updatedAt: Self.baseTime,
      items: [.userText(id: "b", text: String(repeating: "Z", count: CachedTranscriptSnapshots.maximumBytes + 1_000))]
    )
    let firstHuge = isolatedCache.encoded(hugeEntry)
    let secondHuge = isolatedCache.encoded(hugeEntry)
    if case let .tooLarge(count1)? = firstHuge, case let .tooLarge(count2)? = secondHuge {
      XCTAssertGreaterThan(count1, CachedTranscriptSnapshots.maximumBytes)
      XCTAssertEqual(count1, count2)
    } else {
      XCTFail("Expected .tooLarge sentinel for oversized entry")
    }
    XCTAssertEqual(encodeCalls.value, 1, "Oversized unchanged entry must not be re-encoded")
    hugeEntry.updatedAt = Self.baseTime.addingTimeInterval(1)
    _ = isolatedCache.encoded(hugeEntry)
    XCTAssertEqual(encodeCalls.value, 2, "Mutating entry token invalidates .tooLarge sentinel")

    let mixed = CachedTranscriptSnapshots(entries: [
      .init(serverID: "s", sessionID: "small_1", updatedAt: Self.baseTime, items: [.userText(id: "a", text: "a")]),
      hugeEntry,
      .init(serverID: "s", sessionID: "small_2", updatedAt: Self.baseTime, items: [.userText(id: "c", text: "c")]),
    ])
    let mixedData = try XCTUnwrap(mixed.encodedForPersistence())
    let mixedDecoded = try JSONDecoder().decode(CachedTranscriptSnapshots.self, from: mixedData)
    XCTAssertEqual(mixedDecoded.entries.map(\.sessionID), ["small_1", "small_2"])

    // 5. Data-URI headers longer than 128 B (up to 1,024 B) still decode properly (S3).
    let longName = String(repeating: "segment_", count: 24) + "preview.png"
    let pngBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    let longHeaderURI = "data:image/png;name=\(longName);base64,\(pngBytes.base64EncodedString())"
    XCTAssertGreaterThan(longHeaderURI.firstIndex(of: ",")!.utf16Offset(in: longHeaderURI), 128)
    let pageJSON = try JSONSerialization.data(withJSONObject: [
      "data": [[
        "id": "msg_long_header",
        "type": "assistant",
        "content": [[
          "type": "tool",
          "id": "call_img",
          "name": "execute",
          "state": [
            "status": "completed",
            "content": [[
              "type": "file",
              "mime": "image/png",
              "name": "preview.png",
              "uri": longHeaderURI,
            ]],
          ],
        ]],
      ]],
    ])
    let decodedPage = try OpenCodeClient.decodeTranscriptPage(pageJSON)
    if case let .tool(_, call)? = decodedPage.items.first {
      XCTAssertEqual(call.imageAttachments.first?.data, pngBytes)
    } else {
      XCTFail("Expected decoded tool item with inline PNG image")
    }

    // 6. ExperimentalFeaturesCache generation guard drops stale mid-read value and
    //    rejects non-Bool string values like "YES" (M1).
#if !APP_STORE
    let racingDefaults = RacingUserDefaults()
    withDependencies {
      $0.defaultAppStorage = racingDefaults
    } operation: {
      // First read sees stale `false` while simulating a concurrent flip to `true` +
      // `didChangeNotification` before the cache write lock is acquired.
      let first = ExperimentalFeatures.liveValue(.inAppBrowser)
      XCTAssertFalse(first)
      let second = ExperimentalFeatures.liveValue(.inAppBrowser)
      XCTAssertTrue(second, "Stale false read must not overwrite cache after didChangeNotification")
    }
    let stringSuite = "heavy-bench-str-\(UUID().uuidString)"
    let stringDefaults = UserDefaults(suiteName: stringSuite)!
    defer { stringDefaults.removePersistentDomain(forName: stringSuite) }
    stringDefaults.set("YES", forKey: "experimental-in-app-browser")
    withDependencies {
      $0.defaultAppStorage = stringDefaults
    } operation: {
      XCTAssertFalse(ExperimentalFeatures.liveValue(.inAppBrowser))
    }
#endif
  }

  private final class RacingUserDefaults: UserDefaults, @unchecked Sendable {
    private let current = LockIsolated<(value: Bool, didRace: Bool)>((false, false))

    override func object(forKey defaultName: String) -> Any? {
      guard defaultName == "experimental-in-app-browser" else { return nil }
      let snapshot = current.withValue { state -> (Bool, Bool) in
        if !state.didRace {
          state.didRace = true
          state.value = true
          return (false, true)
        }
        return (state.value, false)
      }
      if snapshot.1 {
        NotificationCenter.default.post(name: UserDefaults.didChangeNotification, object: self)
      }
      return snapshot.0
    }
  }

  @MainActor
  private static func runMainActorEquatable16Benchmark(
    textReasoningA: [OpenCodeTranscriptItem],
    textReasoningB: [OpenCodeTranscriptItem],
    inlineImageA: [OpenCodeTranscriptItem],
    inlineImageB: [OpenCodeTranscriptItem],
    toolHeavyA: [OpenCodeTranscriptItem],
    toolHeavyB: [OpenCodeTranscriptItem]
  ) {
    let server = OpenCodeServer(url: "http://127.0.0.1:4096", username: "opencode", password: "")
    let sessions: [OpenCodeSession] = (0..<16).map { i in
      OpenCodeSession(
        id: "ses_heavy_\(i)",
        title: "Heavy \(i)",
        projectID: "proj_0",
        directory: "/work/app",
        updatedAt: baseTime.addingTimeInterval(Double(-i * 60))
      )
    }
    let templates = [textReasoningA, inlineImageA, toolHeavyA]
    let entries: [CachedTranscriptSnapshots.Entry] = sessions.enumerated().map { i, s in
      let suffix = Array(templates[i % templates.count].suffix(SessionFeature.initialFetchLimit))
      return CachedTranscriptSnapshots.Entry(
        serverID: server.persistenceID,
        sessionID: s.id,
        updatedAt: s.updatedAt,
        items: suffix,
        lastAccessedAt: s.updatedAt
      )
    }
    let initialSnapshots = CachedTranscriptSnapshots(entries: entries)
    let storage = ProtectedFileStorage.inMemory()
    let persistence = TranscriptCachePersistence.make(storage: storage)

    withDependencies {
      $0.transcriptCachePersistence = persistence
      $0.homeSnapshotDate = .constant(baseTime)
      $0.date = .constant(baseTime)
    } operation: {
      var home = HomeFeature.State(
        server: server,
        snapshot: OpenCodeHomeSnapshot(projects: [], sessions: sessions, activeSessionIDs: [])
      )
      home.$cachedTranscriptSnapshots.withLock { $0 = initialSnapshots }
      home.transcriptCache[sessions[0].id] = Array(textReasoningB.suffix(SessionFeature.initialFetchLimit))
      home.transcriptCache[sessions[1].id] = Array(inlineImageB.suffix(SessionFeature.initialFetchLimit))
      home.transcriptCache[sessions[2].id] = Array(toolHeavyB.suffix(SessionFeature.initialFetchLimit))

      // Measure unchanged refresh persist across all 16 heavy cached sessions (5 rounds x 3 shapes).
      measure("equatable_16_sessions_ms") {
        var acc = 0
        for _ in 0..<5 {
          for idx in 0..<3 {
            home.persistTranscriptCache(including: sessions[idx].id)
            acc += home.cachedTranscriptSnapshots.entries.count
          }
        }
        return acc
      }
    }
  }

  @MainActor
  private static func runMainActorProjectionTailAppendBenchmark(session60: [OpenCodeTranscriptItem]) {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(identifier: "America/Los_Angeles")!
    let locale = Locale(identifier: "en_US")
    let appended = session60 + [.userText(id: "msg_E621E1F8C36C495A93FC0C247A3E6E5F", text: "Run the targeted suite")]

    let batchCount = 20
    let clock = ContinuousClock()
    var samples: [Double] = []
    var checksum = 0
    for run in 0..<(warmupRuns + measuredRuns) {
      let caches: [SessionTranscriptView.ProjectionCache] = (0..<batchCount).map { step in
        let c = SessionTranscriptView.ProjectionCache()
        let rev1 = UInt64(step * 2 + 1)
        let vis1 = c.resolveVisibleItems(
          items: session60, revision: rev1, visibleLimit: 100,
          browsingWindowStartID: nil, revertMessageID: nil, compute: { session60 }
        )
        _ = c.resolveEntries(
          visibleItems: vis1, allItems: session60, revision: rev1,
          showsWorking: false, failedFinale: false, models: [],
          sentNow: true, mark: nil, now: baseTime, calendar: cal, locale: locale
        )
        return c
      }
      let elapsed = clock.measure {
        for (step, c) in caches.enumerated() {
          let rev2 = UInt64(step * 2 + 2)
          let vis2 = c.resolveVisibleItems(
            items: appended, revision: rev2, visibleLimit: 100,
            browsingWindowStartID: nil, revertMessageID: nil, compute: { appended }
          )
          let (entries2, _) = c.resolveEntries(
            visibleItems: vis2, allItems: appended, revision: rev2,
            showsWorking: true, failedFinale: false, models: [],
            sentNow: true, mark: nil, now: baseTime.addingTimeInterval(0.01), calendar: cal, locale: locale
          )
          checksum &+= entries2.count
        }
      }
      if run >= warmupRuns {
        let ms = Double(elapsed.components.seconds) * 1_000 + Double(elapsed.components.attoseconds) / 1e15
        samples.append(ms)
      }
    }
    printStats("projection_tail_append_ms", samples: samples, checksum: checksum)

    // Verify fast-path equivalence with a cold full build across idle->running and pause stamp.
    let verifyCache = SessionTranscriptView.ProjectionCache()
    let v1 = verifyCache.resolveVisibleItems(
      items: session60, revision: 1, visibleLimit: 100,
      browsingWindowStartID: nil, revertMessageID: nil, compute: { session60 }
    )
    _ = verifyCache.resolveEntries(
      visibleItems: v1, allItems: session60, revision: 1,
      showsWorking: false, failedFinale: false, models: [],
      sentNow: true, mark: nil, now: baseTime, calendar: cal, locale: locale
    )
    let v2 = verifyCache.resolveVisibleItems(
      items: appended, revision: 2, visibleLimit: 100,
      browsingWindowStartID: nil, revertMessageID: nil, compute: { appended }
    )
    let (fastEntries, fastNew) = verifyCache.resolveEntries(
      visibleItems: v2, allItems: appended, revision: 2,
      showsWorking: true, failedFinale: false, models: [],
      sentNow: true, mark: nil, now: baseTime.addingTimeInterval(7200), calendar: cal, locale: locale
    )
    let coldCache = SessionTranscriptView.ProjectionCache()
    let (coldEntries, coldNew) = coldCache.resolveEntries(
      visibleItems: appended, allItems: appended, revision: 2,
      showsWorking: true, failedFinale: false, models: [],
      sentNow: true, mark: nil, now: baseTime.addingTimeInterval(7200), calendar: cal, locale: locale
    )
    XCTAssertEqual(v2, appended)
    XCTAssertEqual(fastEntries, coldEntries)
    XCTAssertEqual(fastNew, coldNew)
  }

  // MARK: - Timing

  private static func measure(_ name: String, body: () -> Int) {
    let clock = ContinuousClock()
    var checksum = 0
    for _ in 0..<warmupRuns {
      checksum &+= autoreleasepool { body() }
    }
    var samples: [Double] = []
    samples.reserveCapacity(measuredRuns)
    for _ in 0..<measuredRuns {
      let elapsed = clock.measure {
        checksum &+= autoreleasepool { body() }
      }
      let ms = Double(elapsed.components.seconds) * 1_000 + Double(elapsed.components.attoseconds) / 1e15
      samples.append(ms)
    }
    printStats(name, samples: samples, checksum: checksum)
  }

  private static func printStats(_ name: String, samples: [Double], checksum: Int) {
    let sorted = samples.sorted()
    let med = sorted[sorted.count / 2]
    let deviations = sorted.map { abs($0 - med) }.sorted()
    let mad = deviations[deviations.count / 2]
    let minV = sorted.first ?? 0
    let maxV = sorted.last ?? 0
    print(String(
      format: "METRIC %@=%.3f mad=%.3f min=%.3f max=%.3f checksum=%d",
      name, med, mad, minV, maxV, checksum
    ))
  }

  // MARK: - Disk cache & byte helpers

  private static func makeDiskSnapshots(
    toolHeavy: [OpenCodeTranscriptItem],
    textReasoning: [OpenCodeTranscriptItem],
    inlineImage: [OpenCodeTranscriptItem],
    pageLimit: Int
  ) -> CachedTranscriptSnapshots {
    let serverID = "srv_bench"
    let lightSlice = Array(textReasoning.prefix(3))
    let toolHeavySlice = Array(toolHeavy.suffix(pageLimit))
    let inlineImageSlice = Array(inlineImage.suffix(pageLimit))
    var entries: [CachedTranscriptSnapshots.Entry] = []
    entries.reserveCapacity(16)
    for i in 0..<16 {
      let t = baseTime.addingTimeInterval(Double(-i * 120))
      let items: [OpenCodeTranscriptItem] = switch i {
      case 0: toolHeavySlice
      case 1, 2, 3: inlineImageSlice
      default: lightSlice
      }
      entries.append(.init(
        serverID: serverID,
        sessionID: "ses_disk_\(i)",
        updatedAt: t,
        items: items,
        lastAccessedAt: t
      ))
    }
    return CachedTranscriptSnapshots(entries: entries)
  }

  private static func unboundedEntryBytes(of snapshots: CachedTranscriptSnapshots) -> Int {
    let encoder = JSONEncoder()
    return snapshots.entries.reduce(0) { sum, entry in
      sum + ((try? encoder.encode(entry).count) ?? 0)
    }
  }

  private static func toolRetainedBytes(in items: [OpenCodeTranscriptItem]) -> Int {
    func jsonBytes(_ v: OpenCodeJSONValue) -> Int {
      switch v {
      case .null, .bool, .number: return 8
      case let .string(s): return s.utf8.count
      case let .array(a): return a.reduce(0) { $0 + jsonBytes($1) }
      case let .object(o): return o.reduce(0) { $0 + $1.key.utf8.count + jsonBytes($1.value) }
      }
    }
    return items.reduce(0) { sum, item in
      guard case let .tool(_, call) = item else { return sum }
      let outBytes = call.output.reduce(0) { $0 + $1.utf8.count }
      let metaBytes = call.metadata.reduce(0) { $0 + $1.key.utf8.count + jsonBytes($1.value) }
      return sum + outBytes + metaBytes
    }
  }

  // MARK: - Deterministic Real-Shape Payloads

  private struct Fixtures {
    var toolHeavyJSON: Data
    var textReasoningJSON: Data
    var inlineImageJSON: Data
  }

  private static func makeFixtures() throws -> Fixtures {
    Fixtures(
      toolHeavyJSON: try makeToolHeavyPayload(),
      textReasoningJSON: try makeTextReasoningPayload(),
      inlineImageJSON: try makeInlineImagePayload()
    )
  }

  private static func msgID(turn: Int, offset: Int, counter: UInt64) -> String {
    let seconds = baseTime.timeIntervalSince1970 - Double((30 - turn) * 180) + Double(offset)
    let ms = UInt64(seconds * 1000)
    let value = (ms &* 0x1000 &+ counter) & 0xFFFF_FFFF_FFFF
    return "msg_" + String(format: "%012llx", value) + "HeavyBench0001"
  }

  private static func fakeJPEGBase64(rawBytes: Int, seed: UInt64) -> String {
    var state = seed &+ 0x9E37_79B9_7F4A_7C15
    var bytes = [UInt8](repeating: 0, count: rawBytes)
    if rawBytes >= 4 {
      bytes[0] = 0xFF; bytes[1] = 0xD8; bytes[2] = 0xFF; bytes[3] = 0xE0
    }
    var i = 4
    while i < rawBytes {
      state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      bytes[i] = UInt8(truncatingIfNeeded: state >> 33)
      i += 1
    }
    return Data(bytes).base64EncodedString()
  }

  private static func repeatText(_ unit: String, targetBytes: Int) -> String {
    let reps = max(1, targetBytes / max(1, unit.utf8.count))
    return String(repeating: unit, count: reps)
  }

  private static func nestedMetadata(seed: Int, depth: Int, width: Int, leafBytes: Int) -> [String: Any] {
    if depth <= 0 {
      var leaf: [String: Any] = [:]
      let pad = repeatText("meta_\(seed)_abcdefghij ", targetBytes: leafBytes)
      for k in 0..<width { leaf["k\(k)"] = "\(pad)#\(k)" }
      return leaf
    }
    var dict: [String: Any] = ["level": depth, "seed": seed]
    for b in 0..<2 {
      dict["branch_\(b)"] = nestedMetadata(seed: seed * 10 + b, depth: depth - 1, width: width, leafBytes: leafBytes)
    }
    return dict
  }

  /// `tool-heavy-session`: 50 msgs, ~1.0 MB raw JSON, ~96% tool:execute, ~1.4% reasoning, ~0.6% text, 4 inline base64 images.
  private static func makeToolHeavyPayload() throws -> Data {
    let imgB64 = fakeJPEGBase64(rawBytes: 30_000, seed: 101)
    var messages: [[String: Any]] = []
    messages.reserveCapacity(50)
    for turn in 0..<25 {
      let uID = msgID(turn: turn, offset: 0, counter: 1)
      let aID = msgID(turn: turn, offset: 12, counter: 2)
      let tMs = (baseTime.timeIntervalSince1970 - Double((30 - turn) * 180) + 12) * 1000
      messages.append(["id": uID, "type": "user", "text": "Check status item \(turn)."])

      var toolContent: [[String: Any]] = [
        ["type": "text", "text": repeatText("row \(turn) status=ok runner=sim elapsed=14ms\n", targetBytes: 15_500)],
        ["type": "text", "text": repeatText("detail \(turn) items=42 queue=0 memory=64MB\n", targetBytes: 15_500)],
      ]
      if turn >= 21 {
        toolContent.append([
          "type": "file",
          "mime": "image/jpeg",
          "name": "shot_\(turn).jpg",
          "uri": "data:image/jpeg;base64,\(imgB64)",
        ])
      }
      let parts: [[String: Any]] = [
        ["type": "reasoning", "text": repeatText("Plan step \(turn) check. ", targetBytes: 560)],
        [
          "type": "tool",
          "id": "call_tool_heavy_\(turn)",
          "name": "execute",
          "state": [
            "status": "completed",
            "input": ["code": "return await check(\(turn));"],
            "content": toolContent,
            "metadata": ["turn": turn, "exit": 0, "summary": repeatText("ok-\(turn) ", targetBytes: 400)],
          ],
          "time": ["created": tMs, "ran": tMs + 10, "completed": tMs + 180],
        ],
        ["type": "text", "text": "Checked item **\(turn)** — everything is healthy (`exit=0`)."],
      ]
      messages.append(["id": aID, "type": "assistant", "content": parts])
    }
    return try JSONSerialization.data(withJSONObject: ["data": Array(messages.reversed())])
  }

  /// `text-reasoning-session`: 50 msgs, ~930 KB raw JSON, ~74% tool:execute (multi-chunk + nested metadata), ~22% reasoning, 0 images.
  private static func makeTextReasoningPayload() throws -> Data {
    var messages: [[String: Any]] = []
    messages.reserveCapacity(50)
    for turn in 0..<25 {
      let uID = msgID(turn: turn, offset: 0, counter: 3)
      let aID = msgID(turn: turn, offset: 15, counter: 4)
      let tMs = (baseTime.timeIntervalSince1970 - Double((30 - turn) * 180) + 15) * 1000
      messages.append(["id": uID, "type": "user", "text": "Reconcile batch \(turn) and compare totals."])

      let isLarge = turn % 5 == 0
      let chunkSize = isLarge ? 14_000 : 8_000
      let chunkCount = isLarge ? 4 : 2
      let toolContent: [[String: Any]] = (0..<chunkCount).map { c in
        ["type": "text", "text": repeatText("record[\(turn):\(c)] key=1040 delta=+124.50 ref=ID\(turn)\(c)\n", targetBytes: chunkSize)]
      }
      let meta = isLarge
        ? nestedMetadata(seed: turn, depth: 4, width: 6, leafBytes: 120)
        : nestedMetadata(seed: turn, depth: 2, width: 4, leafBytes: 80)

      let parts: [[String: Any]] = [
        ["type": "reasoning", "text": repeatText("Comparing batch \(turn) entries against fixture feed. ", targetBytes: 8_100)],
        [
          "type": "tool",
          "id": "call_text_reasoning_\(turn)",
          "name": "execute",
          "state": [
            "status": "completed",
            "input": ["code": "await reconcileBatch({ batch: \(turn), strict: true })"],
            "content": toolContent,
            "metadata": meta,
          ],
          "time": ["created": tMs, "ran": tMs + 20, "completed": tMs + 420],
        ],
        ["type": "text", "text": "Batch **\(turn)** reconciled with `0` discrepancies. See `reports/batch-\(turn).json`."],
      ]
      messages.append(["id": aID, "type": "assistant", "content": parts])
    }
    return try JSONSerialization.data(withJSONObject: ["data": Array(messages.reversed())])
  }

  /// `inline-image-session`: 50 msgs, ~2.1 MB raw JSON, 2 giant >500 KB tool:execute parts with inline JPEG base64.
  private static func makeInlineImagePayload() throws -> Data {
    let giantImgA = fakeJPEGBase64(rawBytes: 420_000, seed: 202)
    let giantImgB = fakeJPEGBase64(rawBytes: 420_000, seed: 303)
    var messages: [[String: Any]] = []
    messages.reserveCapacity(50)
    for turn in 0..<25 {
      let uID = msgID(turn: turn, offset: 0, counter: 5)
      let aID = msgID(turn: turn, offset: 18, counter: 6)
      let tMs = (baseTime.timeIntervalSince1970 - Double((30 - turn) * 180) + 18) * 1000
      messages.append(["id": uID, "type": "user", "text": "Inspect capture \(turn) and verify checksum."])

      var toolContent: [[String: Any]] = [
        ["type": "text", "text": repeatText("event turn=\(turn) status=ok scope=read ttl=60s\n", targetBytes: 17_000)],
        ["type": "text", "text": repeatText("trace_line turn=\(turn) sig=verified slot=\(turn % 8)\n", targetBytes: 17_000)],
      ]
      if turn == 20 {
        toolContent.append([
          "type": "file", "mime": "image/jpeg", "name": "capture_a.jpg",
          "uri": "data:image/jpeg;base64,\(giantImgA)",
        ])
      } else if turn == 23 {
        toolContent.append([
          "type": "file", "mime": "image/jpeg", "name": "capture_b.jpg",
          "uri": "data:image/jpeg;base64,\(giantImgB)",
        ])
      }
      let parts: [[String: Any]] = [
        ["type": "reasoning", "text": repeatText("Validating screenshot \(turn) checksum. ", targetBytes: 1_800)],
        [
          "type": "tool",
          "id": "call_inline_image_\(turn)",
          "name": "execute",
          "state": [
            "status": "completed",
            "input": ["code": "await captureFrame(\(turn))"],
            "content": toolContent,
            "metadata": ["turn": turn, "mode": "local", "trace": repeatText("hex\(turn) ", targetBytes: 300)],
          ],
          "time": ["created": tMs, "ran": tMs + 15, "completed": tMs + 250],
        ],
        ["type": "text", "text": "Capture **\(turn)** verified."],
      ]
      messages.append(["id": aID, "type": "assistant", "content": parts])
    }
    return try JSONSerialization.data(withJSONObject: ["data": Array(messages.reversed())])
  }
}