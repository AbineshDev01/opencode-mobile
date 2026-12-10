import CoreGraphics
import Foundation
import RuneMermaidKit
import Synchronization
import UIKit

/// Thread-safe, off-main scene cache and serial streaming queue for `RuneMermaidEngine`.
///
/// Mirrors `MermaidLayout`'s warming contract without touching `JavaScriptCore` or `WKWebView`:
/// - Off-main Markdown parsing warms closed diagrams so cards know their exact aspect height
///   on frame 1 with zero placeholder jump (including across memory warnings).
/// - Streaming prefix eligibility (`streamablePrefix(for:)`) is memoized per complete prefix
///   so mid-line token deltas are O(1), subsequent complete lines use lightweight syntax
///   validation, and transiently incomplete blocks (`rect`, `subgraph`) peel cleanly instead
///   of flashing back to code.
/// - All streaming renders (`mode: .growing` / `.settled`) run in strict FIFO order on one
///   serial background queue so `steady.rs` memory is never mutated out of order or on main.
nonisolated enum NativeMermaidCache {
  private enum Outcome: Sendable {
    case rendered(RuneMermaidScene)
    case unsupported
  }

  /// Theme-independent geometry stored per source so frame-1 pre-warmed heights match
  /// `NativeMermaidDrawing.cardHeight(...)` identically in both Light and Dark modes.
  struct WarmGeometry: Sendable, Equatable {
    let width: CGFloat
    let height: CGFloat
    let cardPad: CGFloat
    let title: String?
  }

  private enum SourceSummary: Sendable {
    case sized(WarmGeometry)
    case unsupported
  }

  private enum PrefixResolution: Sendable {
    case notEligible
    case streamable(String)
  }

  private struct SceneKey: Hashable, Sendable {
    let source: String
    let dark: Bool
    let widthBucket: Int
  }

  private struct BoundedMap<Key: Hashable & Sendable, Value: Sendable>: Sendable {
    let capacity: Int
    private(set) var values: [Key: Value] = [:]
    private(set) var order: [Key] = []

    init(capacity: Int = NativeMermaidCache.capacity) {
      self.capacity = capacity
    }

    subscript(key: Key) -> Value? {
      get { values[key] }
      set {
        if let newValue {
          if values.updateValue(newValue, forKey: key) == nil {
            order.append(key)
          }
          while order.count > capacity {
            values[order.removeFirst()] = nil
          }
        } else if values.removeValue(forKey: key) != nil {
          order.removeAll { $0 == key }
        }
      }
    }

    mutating func removeAll() {
      values.removeAll()
      order.removeAll()
    }
  }

  private struct State: Sendable {
    var outcomes = BoundedMap<SceneKey, Outcome>()
    /// Preserved across memory warnings so scrolled rows never jump back to 180 pt placeholders.
    var summaries = BoundedMap<String, SourceSummary>()
    /// Memoized resolved streamable prefixes for open fences (including peeled fallbacks).
    var streamablePrefixes = BoundedMap<String, PrefixResolution>()
  }

  static let defaultWarmWidth: CGFloat = 390
  static let capacity = 64

  private static let state = Mutex(State())
  private static let queue = DispatchQueue(label: "ai.opencode.native-mermaid", qos: .userInitiated)
  private static let nextID = Atomic<UInt64>(1)
  private static let memoryWarning: MemoryWarningObserver = {
    let observer = MemoryWarningObserver()
    observer.start { purge(keepSummaries: true) }
    return observer
  }()

  /// Allocates a unique non-zero `streamID` for a mounted streaming `NativeMermaidCard`.
  static func nextStreamID() -> UInt64 {
    _ = memoryWarning
    return nextID.wrappingAdd(1, ordering: .relaxed).oldValue
  }

  /// Quantizes available widths to 4 pt buckets so minor layout rounding hits the cache.
  static func widthBucket(_ width: CGFloat) -> Int {
    let clamped = max(width, 64)
    return Int((clamped / 4).rounded()) * 4
  }

  private static func hasDrawableContent(_ scene: RuneMermaidScene) -> Bool {
    scene.width > 0 && scene.height > 0
      && scene.pieces.contains { !$0.ops.isEmpty || !$0.labels.isEmpty }
  }

  private static func renderDrawableScene(
    source: String,
    dark: Bool,
    maxWidth: CGFloat,
    mode: RuneMermaidStreamMode,
    streamID: UInt64,
    allowRepair: Bool
  ) -> RuneMermaidScene? {
    let width = max(maxWidth, 64)
    if let scene = RuneMermaidEngine.render(
      source: source,
      dark: dark,
      maxWidth: width,
      mode: mode,
      streamID: streamID
    ), hasDrawableContent(scene) {
      return scene
    }
    guard allowRepair else { return nil }
    let repaired = MermaidRepair.repair(source)
    guard repaired != source else { return nil }
    guard let repairedScene = RuneMermaidEngine.render(
      source: repaired,
      dark: dark,
      maxWidth: width,
      mode: .still,
      streamID: 0
    ), hasDrawableContent(repairedScene) else {
      return nil
    }
    return repairedScene
  }

  /// Most recently cached rendered scene for `(source, dark)` at any width, so frame-1 rendering
  /// in Light Mode or on scroll-back avoids a `ProgressView` flash before `GeometryReader` reports.
  static func cachedAnyWidth(source: String, dark: Bool) -> RuneMermaidScene? {
    _ = memoryWarning
    return state.withLock { state in
      for key in state.outcomes.order.reversed() where key.source == source && key.dark == dark {
        if case let .rendered(scene)? = state.outcomes[key] {
          return scene
        }
      }
      return nil
    }
  }

  /// Cached theme-independent geometry for `source`, for frame-1 height sizing.
  static func warmGeometry(source: String) -> WarmGeometry? {
    state.withLock { state in
      if case let .sized(geometry)? = state.summaries[source] {
        return geometry
      }
      return nil
    }
  }

  /// Whether `source` is already known to be unsupported by `RuneMermaidEngine`.
  static func cachedUnsupported(source: String) -> Bool {
    state.withLock { state in
      if case .unsupported? = state.summaries[source] {
        return true
      }
      return false
    }
  }

  /// Resolves a complete-line open-fence prefix into the best streamable Mermaid source, or `nil`
  /// if no drawable element has arrived yet.
  /// - Memoized (including peeled fallbacks) so mid-line token deltas are always O(1).
  /// - Once a shorter prefix of this fence is already streamable, validates newer lines via
  ///   lightweight `isSupported` and peels back transiently unparseable lines (e.g. unclosed
  ///   `rect`/`subgraph`) of any depth so a mounted `NativeMermaidCard` never flashes back to `.code`.
  /// - Caches the first-promotion scene so the newly mounted card avoids a 180 pt placeholder bounce.
  static func streamablePrefix(for prefix: String) -> String? {
    _ = memoryWarning
    guard !prefix.isEmpty else { return nil }

    let lookup: (hit: PrefixResolution?, ancestor: (line: String, resolved: String)?) = state.withLock { state in
      if let hit = state.streamablePrefixes[prefix] {
        return (hit, nil)
      }
      var cursor = prefix[...]
      while let nl = cursor.lastIndex(where: \.isNewline) {
        cursor = cursor[..<nl]
        let candidate = cursor.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !candidate.isEmpty else { break }
        if case let .streamable(resolved)? = state.streamablePrefixes[candidate] {
          return (nil, (candidate, resolved))
        }
      }
      return (nil, nil)
    }

    if let hit = lookup.hit {
      switch hit {
      case .notEligible: return nil
      case let .streamable(resolved): return resolved
      }
    }

    if let ancestor = lookup.ancestor {
      var resolved = ancestor.resolved
      if RuneMermaidEngine.isSupported(prefix) {
        resolved = prefix
      } else {
        var cursor = prefix[...]
        while let nl = cursor.lastIndex(where: \.isNewline) {
          cursor = cursor[..<nl]
          let candidate = cursor.trimmingCharacters(in: .whitespacesAndNewlines)
          if candidate.isEmpty || candidate == ancestor.line { break }
          if RuneMermaidEngine.isSupported(candidate) {
            resolved = candidate
            break
          }
        }
      }
      state.withLock { state in
        state.streamablePrefixes[resolved] = .streamable(resolved)
        state.streamablePrefixes[prefix] = .streamable(resolved)
      }
      return resolved
    }

    // First promotion: confirm at least one drawable piece exists and cache the scene for frame 1.
    if let scene = renderDrawableScene(
      source: prefix,
      dark: true,
      maxWidth: defaultWarmWidth,
      mode: .still,
      streamID: 0,
      allowRepair: false
    ) {
      let key = SceneKey(source: prefix, dark: true, widthBucket: widthBucket(defaultWarmWidth))
      remember(.rendered(scene), for: key, source: prefix)
      state.withLock { $0.streamablePrefixes[prefix] = .streamable(prefix) }
      return prefix
    }
    state.withLock { $0.streamablePrefixes[prefix] = .notEligible }
    return nil
  }

  /// Warms a closed Mermaid block off the main thread during Markdown parsing so the card
  /// lays out at its final aspect height on frame 1 with zero jump.
  static func warm(_ source: String) {
    _ = memoryWarning
    guard !source.isEmpty else { return }
    let alreadyKnown = state.withLock { $0.summaries[source] != nil }
    guard !alreadyKnown else { return }
    if Thread.isMainThread {
      queue.async { _ = computeStill(source: source, dark: true, maxWidth: defaultWarmWidth) }
    } else {
      queue.sync { _ = computeStill(source: source, dark: true, maxWidth: defaultWarmWidth) }
    }
  }

  /// Renders a closed diagram off the main actor, caching the result (with a one-shot
  /// `MermaidRepair` fallback on parse failure, cached under the original source).
  static func render(source: String, dark: Bool, maxWidth: CGFloat) async -> RuneMermaidScene? {
    _ = memoryWarning
    let key = SceneKey(source: source, dark: dark, widthBucket: widthBucket(maxWidth))
    if let hit = state.withLock({ $0.outcomes[key] }) {
      if case let .rendered(scene) = hit { return scene }
      return nil
    }
    return await withCheckedContinuation { continuation in
      queue.async {
        let outcome = computeStill(source: source, dark: dark, maxWidth: maxWidth)
        if case let .rendered(scene) = outcome {
          continuation.resume(returning: scene)
        } else {
          continuation.resume(returning: nil)
        }
      }
    }
  }

  /// Renders a live streaming or settling frame on the serial queue so `steady.rs` memory
  /// updates stay strictly ordered and off the main thread.
  static func renderStreaming(
    source: String,
    dark: Bool,
    maxWidth: CGFloat,
    mode: RuneMermaidStreamMode,
    streamID: UInt64
  ) async -> RuneMermaidScene? {
    _ = memoryWarning
    let width = max(maxWidth, 64)
    return await withCheckedContinuation { continuation in
      queue.async {
        let scene = renderDrawableScene(
          source: source,
          dark: dark,
          maxWidth: width,
          mode: mode,
          streamID: streamID,
          allowRepair: mode == .settled
        )
        if mode == .settled {
          let key = SceneKey(source: source, dark: dark, widthBucket: widthBucket(width))
          remember(scene.map(Outcome.rendered) ?? .unsupported, for: key, source: source)
        }
        continuation.resume(returning: scene)
      }
    }
  }

  /// Evicts steady-layout memory for `streamID` in order after any queued streaming renders.
  static func dropStream(_ streamID: UInt64) {
    guard streamID != 0 else { return }
    queue.async {
      RuneMermaidEngine.dropStream(streamID)
    }
  }

  /// Produces a high-resolution vector-PDF-backed viewer image for `TranscriptImageViewer`,
  /// returning `nil` if `RuneMermaidEngine` does not support `source`.
  static func viewerImage(
    source: String,
    theme: MermaidTheme,
    scale: CGFloat,
    screen: CGSize
  ) async -> UIImage? {
    let dark = theme == .dark
    let width = max(screen.width - 32, 64)
    guard let scene = await render(source: source, dark: dark, maxWidth: width) else {
      return nil
    }
    return await Task.detached(priority: .userInitiated) {
      NativeMermaidDrawing.viewerImage(scene: scene, dark: dark, scale: scale, screen: screen)
    }.value
  }

  /// Drops cached scenes on memory warnings (preserving lightweight layout summaries so scrolled
  /// rows keep their height) or clears everything when `keepSummaries` is `false` (for tests).
  static func purge(keepSummaries: Bool = true) {
    state.withLock { state in
      state.outcomes.removeAll()
      state.streamablePrefixes.removeAll()
      if !keepSummaries {
        state.summaries.removeAll()
      }
    }
  }

  private static func computeStill(source: String, dark: Bool, maxWidth: CGFloat) -> Outcome {
    let width = max(maxWidth, 64)
    let key = SceneKey(source: source, dark: dark, widthBucket: widthBucket(width))
    if let hit = state.withLock({ $0.outcomes[key] }) {
      return hit
    }
    let scene = renderDrawableScene(
      source: source,
      dark: dark,
      maxWidth: width,
      mode: .still,
      streamID: 0,
      allowRepair: true
    )
    let outcome: Outcome = scene.map(Outcome.rendered) ?? .unsupported
    remember(outcome, for: key, source: source)
    return outcome
  }

  private static func remember(_ outcome: Outcome, for key: SceneKey, source: String) {
    state.withLock { state in
      state.outcomes[key] = outcome
      switch outcome {
      case let .rendered(scene):
        state.summaries[source] = .sized(WarmGeometry(
          width: scene.width,
          height: scene.height,
          cardPad: scene.cardPad,
          title: scene.title
        ))
      case .unsupported:
        state.summaries[source] = .unsupported
      }
    }
  }
}