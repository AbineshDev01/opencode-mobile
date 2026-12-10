/// A value a view makes once, however often SwiftUI rebuilds the view.
///
/// `@State(initialValue:)` evaluates its argument on every render of the view
/// that makes it, so anything built there — a monitor that reads defaults and
/// parses addresses, a store that opens a dozen shared keys — is work thrown
/// away but for the first. A view whose value needs what it was handed keeps
/// one of these in `@State` and asks it while it draws:
///
///     @State private var slot = MadeOnce<ConnectionMonitor>()
///
///     private var monitor: ConnectionMonitor {
///       slot.make { ConnectionMonitor(server: server, link: link) }
///     }
@MainActor
final class MadeOnce<Value> {
  private var value: Value?

  // Explicit and nonisolated: avoids `swift_task_deinitOnExecutor` crash on iOS 26.0–26.2
  // when SwiftUI releases a throwaway `@State` default inside a task-local scope
  // (swiftlang/swift#88036; see `ConnectionMonitor`).
  nonisolated deinit {}

  func make(_ build: () -> Value) -> Value {
    if let value { return value }
    let made = build()
    value = made
    return made
  }
}
