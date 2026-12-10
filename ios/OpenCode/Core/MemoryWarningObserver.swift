import Synchronization
import UIKit

/// Runs a cache's purge on every memory warning for as long as the cache
/// keeps it: `private let memoryWarning = MemoryWarningObserver()`, then
/// `memoryWarning.start(center: center) { [weak self] in self?.purge() }` in
/// `init`. The purge runs on the posting thread (the main thread for the
/// system's warnings) unless `queue` is set. Tests pass a private center, so
/// another test's warning can't empty a cache mid-check.
nonisolated final class MemoryWarningObserver: Sendable {
  private let observer = Mutex<(center: NotificationCenter, token: any NSObjectProtocol)?>(nil)

  init() {}

  func start(
    center: NotificationCenter = .default,
    queue: OperationQueue? = nil,
    purge: @escaping @Sendable () -> Void
  ) {
    let previous = observer.withLock { observer -> (center: NotificationCenter, token: any NSObjectProtocol)? in
      let old = observer
      let token = center.addObserver(
        forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: queue
      ) { _ in purge() }
      observer = (center, token)
      return old
    }
    if let previous { previous.center.removeObserver(previous.token) }
  }

  func startIfNeeded(
    center: NotificationCenter = .default,
    queue: OperationQueue? = nil,
    purge: @escaping @Sendable () -> Void
  ) {
    observer.withLock { observer in
      guard observer == nil else { return }
      let token = center.addObserver(
        forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: queue
      ) { _ in purge() }
      observer = (center, token)
    }
  }

  func stop() {
    let previous = observer.withLock { observer -> (center: NotificationCenter, token: any NSObjectProtocol)? in
      defer { observer = nil }
      return observer
    }
    if let previous { previous.center.removeObserver(previous.token) }
  }

  deinit {
    stop()
  }
}
