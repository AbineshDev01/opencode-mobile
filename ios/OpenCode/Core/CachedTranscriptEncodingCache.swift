import Foundation
import Synchronization

nonisolated extension CachedTranscriptSnapshots {
  final class EncodingToken: Sendable {}

  /// Memoizes default-`JSONEncoder` bytes per immutable `Entry` token so updating
  /// one session reuses the serialized bytes of unchanged cached sessions across
  /// writes, and remembers oversized (`> maximumBytes`) entries as zero-byte
  /// sentinels so they are skipped in O(1) without repeated serialization.
  final class EntryEncodingCache: Sendable {
    enum Result: Equatable, Sendable {
      case encoded(Data)
      case tooLarge(byteCount: Int)

      fileprivate var retainedBytes: Int {
        switch self {
        case let .encoded(data): data.count
        case .tooLarge: 0
        }
      }
    }

    private static let maximumCachedBytes = 8 * 1024 * 1024

    private struct Record: Sendable {
      weak var token: EncodingToken?
      var result: Result
      var tick: UInt64
    }

    private struct Storage: Sendable {
      var records: [ObjectIdentifier: Record] = [:]
      var totalBytes = 0
      var tick: UInt64 = 0
    }

    private let storage = Mutex<Storage>(Storage())
    private let memoryWarning = MemoryWarningObserver()
    private let encodeEntry: @Sendable (Entry) -> Data?

    init(
      notificationCenter: NotificationCenter = .default,
      encode: @escaping @Sendable (Entry) -> Data? = { try? JSONEncoder().encode($0) }
    ) {
      encodeEntry = encode
      memoryWarning.start(center: notificationCenter) { [weak self] in self?.clear() }
    }

    func clear() {
      storage.withLock { $0 = Storage() }
    }

    func encoded(_ entry: Entry) -> Result? {
      let token = entry.encodingToken
      let id = ObjectIdentifier(token)
      if let hit = storage.withLock({ state -> Result? in
        guard let record = state.records[id], record.token === token else { return nil }
        state.tick &+= 1
        state.records[id]?.tick = state.tick
        return record.result
      }) {
        return hit
      }
      guard let data = encodeEntry(entry) else { return nil }
      let result: Result = data.count <= CachedTranscriptSnapshots.maximumBytes
        ? .encoded(data)
        : .tooLarge(byteCount: data.count)
      storage.withLock { state in
        if state.records.count > 32 {
          state.records = state.records.filter { $0.value.token != nil }
          state.totalBytes = state.records.values.reduce(0) { $0 + $1.result.retainedBytes }
        }
        if let existing = state.records.removeValue(forKey: id) {
          state.totalBytes -= existing.result.retainedBytes
        }
        state.tick &+= 1
        state.records[id] = Record(token: token, result: result, tick: state.tick)
        state.totalBytes += result.retainedBytes
        while state.totalBytes > Self.maximumCachedBytes,
              let oldest = state.records
                .filter({ $0.value.result.retainedBytes > 0 })
                .min(by: { $0.value.tick < $1.value.tick })?.key {
          if let removed = state.records.removeValue(forKey: oldest) {
            state.totalBytes -= removed.result.retainedBytes
          }
        }
      }
      return result
    }
  }

  static let encodingCache = EntryEncodingCache()
}