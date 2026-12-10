import ComposableArchitecture

/// Reference box so a post-reduce watch pass holds a single 8-byte pointer on
/// the reducer stack while child reducers execute.
nonisolated final class ReducerWatchBox<Value> {
  let value: Value

  init(_ value: Value) {
    self.value = value
  }
}

/// Heap-boxes a composed `Reducer` once when built so `-Onone` Debug frames hold
/// a 16-byte `Reduce` closure instead of spilling tens of KB of nested
/// `CombineReducers` / `_PresentationReducer` tuples onto a phone's 1 MB stack.
final class BoxedReducer<Wrapped: Reducer> {
  nonisolated deinit {}  // swiftlang/swift#88036; see ConnectionMonitor
  let wrapped: Wrapped

  init(_ wrapped: Wrapped) {
    self.wrapped = wrapped
  }

  @inline(never)
  func reduce(into state: inout Wrapped.State, action: Wrapped.Action) -> Effect<Wrapped.Action> {
    wrapped._reduce(into: &state, action: action)
  }
}

extension Reducer {
  func boxed() -> Reduce<State, Action> {
    let box = BoxedReducer(self)
    return Reduce { state, action in
      box.reduce(into: &state, action: action)
    }
  }
}

/// Memoizes a feature's built reducer closure per reducer instance while
/// exposing child caches (`appFeature.bodyCache.home.session`) directly.
@dynamicMemberLookup
final class ReducerBodyCache<State, Action, Children>: @unchecked Sendable {
  nonisolated deinit {}  // swiftlang/swift#88036; see ConnectionMonitor
  var reduce: ((inout State, Action) -> Effect<Action>)?
  let children: Children
  private(set) var buildCount = 0

  init(_ children: Children) {
    self.children = children
  }

  init() where Children == Void {
    self.children = ()
  }

  subscript<T>(dynamicMember keyPath: KeyPath<Children, T>) -> T {
    children[keyPath: keyPath]
  }

  @inline(never)
  func install(_ build: () -> some Reducer<State, Action>) -> (inout State, Action) -> Effect<Action> {
    buildCount += 1
    let built = build()
    let reduce: (inout State, Action) -> Effect<Action> = { state, action in
      built._reduce(into: &state, action: action)
    }
    self.reduce = reduce
    return reduce
  }
}
