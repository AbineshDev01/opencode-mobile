import Foundation
import OpenCodeCoreFFI

/// Errors surfaced by the native `opencode_core` library.
///
/// The error message is captured immediately from the thread-local
/// `opencode_core_last_error()` buffer on the calling thread before returning.
public enum OpenCodeCoreError: Error, Sendable, Equatable, CustomStringConvertible {
    case abiMismatch(expected: UInt32, actual: UInt32)
    case invalidArgument(String)
    case invalidJson(String)
    case invalidInput(String)
    case notFound(String)
    case limitExceeded(String)
    case internalError(String)
    case unknown(status: Int32, message: String)
    case closedHandle
    case nullResult

    public var description: String {
        switch self {
        case let .abiMismatch(expected, actual):
            return "opencode_core ABI mismatch: expected \(expected), got \(actual)"
        case let .invalidArgument(msg):
            return "InvalidArgument: \(msg)"
        case let .invalidJson(msg):
            return "InvalidJson: \(msg)"
        case let .invalidInput(msg):
            return "InvalidInput: \(msg)"
        case let .notFound(msg):
            return "NotFound: \(msg)"
        case let .limitExceeded(msg):
            return "LimitExceeded: \(msg)"
        case let .internalError(msg):
            return "Internal: \(msg)"
        case let .unknown(status, msg):
            return "Unknown(\(status)): \(msg)"
        case .closedHandle:
            return "Native handle has already been closed"
        case .nullResult:
            return "Native call returned a null result"
        }
    }
}

// MARK: - Internal FFI Helpers

@inline(__always)
private func readLastErrorMessage() -> String {
    guard let cStr = opencode_core_last_error() else {
        return ""
    }
    return String(cString: cStr)
}

@inline(__always)
private func checkStatus(_ status: CoreStatus) throws {
    let code = Int32(status.rawValue)
    if code == 0 {
        return
    }
    let message = readLastErrorMessage()
    switch code {
    case 1: throw OpenCodeCoreError.invalidArgument(message)
    case 2: throw OpenCodeCoreError.invalidJson(message)
    case 3: throw OpenCodeCoreError.invalidInput(message)
    case 4: throw OpenCodeCoreError.notFound(message)
    case 5: throw OpenCodeCoreError.limitExceeded(message)
    case 6: throw OpenCodeCoreError.internalError(message)
    default: throw OpenCodeCoreError.unknown(status: code, message: message)
    }
}

@inline(__always)
private func takeCoreString(_ ptr: OpaquePointer?) throws -> String {
    guard let ptr else {
        throw OpenCodeCoreError.nullResult
    }
    defer { opencode_core_string_free(ptr) }
    let len = opencode_core_string_len(ptr)
    if len == 0 {
        return ""
    }
    guard let bytes = opencode_core_string_ptr(ptr) else {
        return ""
    }
    let buffer = UnsafeBufferPointer(start: bytes, count: len)
    return String(decoding: buffer, as: UTF8.self)
}

@inline(__always)
private func withUtf8Bytes<R>(
    _ string: String,
    _ body: (UnsafePointer<UInt8>, Int) throws -> R
) rethrows -> R {
    var copy = string
    return try copy.withUTF8 { buffer in
        if let base = buffer.baseAddress {
            return try body(base, buffer.count)
        }
        var empty: UInt8 = 0
        return try withUnsafePointer(to: &empty) { ptr in
            try body(ptr, 0)
        }
    }
}

@inline(__always)
private func withOptionalUtf8Bytes<R>(
    _ string: String?,
    _ body: (UnsafePointer<UInt8>?, Int) throws -> R
) rethrows -> R {
    guard let string else {
        return try body(nil, 0)
    }
    return try withUtf8Bytes(string) { ptr, len in
        try body(ptr, len)
    }
}

@inline(__always)
private func withDataBytes<R>(
    _ data: Data,
    _ body: (UnsafePointer<UInt8>, Int) throws -> R
) rethrows -> R {
    try data.withUnsafeBytes { rawBuffer in
        if let base = rawBuffer.bindMemory(to: UInt8.self).baseAddress {
            return try body(base, rawBuffer.count)
        }
        var empty: UInt8 = 0
        return try withUnsafePointer(to: &empty) { ptr in
            try body(ptr, 0)
        }
    }
}

@inline(__always)
private func callString(
    _ input: String,
    _ fn: (UnsafePointer<UInt8>?, Int, UnsafeMutablePointer<OpaquePointer?>?) -> CoreStatus
) throws -> String {
    var out: OpaquePointer?
    let status = withUtf8Bytes(input) { ptr, len in
        fn(ptr, len, &out)
    }
    if Int32(status.rawValue) != 0 {
        if let out {
            opencode_core_string_free(out)
        }
        try checkStatus(status)
    }
    return try takeCoreString(out)
}

// MARK: - Stateless Facade

/// Stateless entry points into the native `opencode_core` library.
public enum OpenCodeCore {
    public static let expectedABI: UInt32 = 1

    public nonisolated static func abiVersion() -> UInt32 {
        opencode_core_abi_version()
    }

    public nonisolated static func verifyABI() throws {
        let actual = opencode_core_abi_version()
        guard actual == expectedABI else {
            throw OpenCodeCoreError.abiMismatch(expected: expectedABI, actual: actual)
        }
    }

    public nonisolated static func lastStatus() -> Int32 {
        Int32(opencode_core_last_status().rawValue)
    }

    public nonisolated static func lastError() -> String {
        readLastErrorMessage()
    }

    public nonisolated static func normalizeOrigin(_ input: String) throws -> String {
        try callString(input, opencode_core_normalize_origin)
    }

    public nonisolated static func classifyRoute(_ input: String) throws -> String {
        try callString(input, opencode_core_classify_route)
    }

    public nonisolated static func allowsInsecureHttp(_ url: String) throws -> Bool {
        var allowed = false
        let status = withUtf8Bytes(url) { ptr, len in
            opencode_core_allows_insecure_http(ptr, len, &allowed)
        }
        try checkStatus(status)
        return allowed
    }

    public nonisolated static func parsePairingLink(_ input: String) throws -> String {
        try callString(input, opencode_core_parse_pairing_link)
    }

    public nonisolated static func serverPersistenceId(profileJson: String) throws -> String {
        try callString(profileJson, opencode_core_server_persistence_id)
    }

    public nonisolated static func evaluateRetry(requestJson: String) throws -> String {
        try callString(requestJson, opencode_core_evaluate_retry)
    }

    public nonisolated static func mergeTranscript(requestJson: String) throws -> String {
        try callString(requestJson, opencode_core_merge_transcript)
    }

    public nonisolated static func buildTranscriptEntries(requestJson: String) throws -> String {
        try callString(requestJson, opencode_core_build_transcript_entries)
    }

    public nonisolated static func summarizeToolCall(toolJson: String) throws -> String {
        try callString(toolJson, opencode_core_summarize_tool_call)
    }

    public nonisolated static func dedupeFileRefs(refsJson: String) throws -> String {
        try callString(refsJson, opencode_core_dedupe_file_refs)
    }

    public nonisolated static func formatModelPrompt(inputJson: String) throws -> String {
        try callString(inputJson, opencode_core_format_model_prompt)
    }

    public nonisolated static func parseMarkdown(_ input: String) throws -> String {
        try callString(input, opencode_core_parse_markdown)
    }

    public nonisolated static func healMarkdownTail(_ input: String) throws -> String {
        try callString(input, opencode_core_heal_markdown_tail)
    }

    public nonisolated static func highlightCode(_ code: String, language: String? = nil) throws -> String {
        var out: OpaquePointer?
        let status = withUtf8Bytes(code) { codePtr, codeLen in
            withOptionalUtf8Bytes(language) { langPtr, langLen in
                opencode_core_highlight_code(codePtr, codeLen, langPtr, langLen, &out)
            }
        }
        if Int32(status.rawValue) != 0 {
            if let out {
                opencode_core_string_free(out)
            }
            try checkStatus(status)
        }
        return try takeCoreString(out)
    }

    public nonisolated static func parseUnifiedDiff(_ patch: String) throws -> String {
        try callString(patch, opencode_core_parse_unified_diff)
    }

    public nonisolated static func diffPreviewLines(_ patch: String, limit: Int) throws -> String {
        guard limit >= 0 else {
            throw OpenCodeCoreError.invalidArgument("limit must be non-negative")
        }
        var out: OpaquePointer?
        let status = withUtf8Bytes(patch) { ptr, len in
            opencode_core_diff_preview_lines(ptr, len, limit, &out)
        }
        if Int32(status.rawValue) != 0 {
            if let out {
                opencode_core_string_free(out)
            }
            try checkStatus(status)
        }
        return try takeCoreString(out)
    }

    public nonisolated static func rankModels(requestJson: String) throws -> String {
        try callString(requestJson, opencode_core_rank_models)
    }

    public nonisolated static func fuzzySearch(requestJson: String) throws -> String {
        try callString(requestJson, opencode_core_fuzzy_search)
    }

    public nonisolated static func detectAutocomplete(requestJson: String) throws -> String {
        try callString(requestJson, opencode_core_detect_autocomplete)
    }

    public nonisolated static func selectCacheEvictions(requestJson: String) throws -> String {
        try callString(requestJson, opencode_core_select_cache_evictions)
    }
}

// MARK: - Stateful Handles

/// Stateful Server-Sent Events stream decoder.
public final class SseDecoder: @unchecked Sendable {
    private let lock = NSLock()
    private var handle: OpaquePointer?

    public init(maxFrameBytes: Int = 1_048_576, requireConnectedFirst: Bool = false) throws {
        guard maxFrameBytes >= 0 else {
            throw OpenCodeCoreError.invalidArgument("maxFrameBytes must be non-negative")
        }
        guard let ptr = opencode_core_sse_new(maxFrameBytes, requireConnectedFirst) else {
            throw OpenCodeCoreError.nullResult
        }
        self.handle = ptr
    }

    public func push(_ chunk: Data) throws -> String {
        lock.lock()
        defer { lock.unlock() }
        guard let handle else {
            throw OpenCodeCoreError.closedHandle
        }
        var out: OpaquePointer?
        let status = withDataBytes(chunk) { ptr, len in
            opencode_core_sse_push(handle, ptr, len, &out)
        }
        if Int32(status.rawValue) != 0 {
            if let out {
                opencode_core_string_free(out)
            }
            try checkStatus(status)
        }
        return try takeCoreString(out)
    }

    public func push(_ chunk: String) throws -> String {
        try push(Data(chunk.utf8))
    }

    public func close() {
        lock.lock()
        defer { lock.unlock() }
        if let handle {
            opencode_core_sse_free(handle)
            self.handle = nil
        }
    }

    deinit {
        if let handle {
            opencode_core_sse_free(handle)
        }
    }
}

/// Stateful event batcher with active-session prioritization and flush cadence.
public final class EventBatcher: @unchecked Sendable {
    private let lock = NSLock()
    private var handle: OpaquePointer?

    public init(flushIntervalMs: UInt64, maxBatchEvents: Int, bufferCapacity: Int) throws {
        guard maxBatchEvents >= 0, bufferCapacity >= 0 else {
            throw OpenCodeCoreError.invalidArgument("maxBatchEvents and bufferCapacity must be non-negative")
        }
        guard let ptr = opencode_core_batcher_new(flushIntervalMs, maxBatchEvents, bufferCapacity) else {
            throw OpenCodeCoreError.nullResult
        }
        self.handle = ptr
    }

    public func setActiveSession(_ sessionId: String?) throws {
        lock.lock()
        defer { lock.unlock() }
        guard let handle else {
            throw OpenCodeCoreError.closedHandle
        }
        let status = withOptionalUtf8Bytes(sessionId) { ptr, len in
            opencode_core_batcher_set_active_session(handle, ptr, len)
        }
        try checkStatus(status)
    }

    public func push(eventJson: String, nowMs: UInt64) throws -> UInt32 {
        lock.lock()
        defer { lock.unlock() }
        guard let handle else {
            throw OpenCodeCoreError.closedHandle
        }
        var outcome: UInt32 = 0
        let status = withUtf8Bytes(eventJson) { ptr, len in
            opencode_core_batcher_push(handle, ptr, len, nowMs, &outcome)
        }
        try checkStatus(status)
        return outcome
    }

    public func shouldFlush(nowMs: UInt64) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let handle else {
            return false
        }
        return opencode_core_batcher_should_flush(handle, nowMs)
    }

    public func drain(nowMs: UInt64) throws -> String {
        lock.lock()
        defer { lock.unlock() }
        guard let handle else {
            throw OpenCodeCoreError.closedHandle
        }
        var out: OpaquePointer?
        let status = opencode_core_batcher_drain(handle, nowMs, &out)
        if Int32(status.rawValue) != 0 {
            if let out {
                opencode_core_string_free(out)
            }
            try checkStatus(status)
        }
        return try takeCoreString(out)
    }

    public func close() {
        lock.lock()
        defer { lock.unlock() }
        if let handle {
            opencode_core_batcher_free(handle)
            self.handle = nil
        }
    }

    deinit {
        if let handle {
            opencode_core_batcher_free(handle)
        }
    }
}

/// Incremental streaming Markdown parser.
public final class MarkdownStream: @unchecked Sendable {
    private let lock = NSLock()
    private var handle: OpaquePointer?

    public init() throws {
        guard let ptr = opencode_core_markdown_stream_new() else {
            throw OpenCodeCoreError.nullResult
        }
        self.handle = ptr
    }

    public func update(text: String, streaming: Bool) throws -> String {
        lock.lock()
        defer { lock.unlock() }
        guard let handle else {
            throw OpenCodeCoreError.closedHandle
        }
        var out: OpaquePointer?
        let status = withUtf8Bytes(text) { ptr, len in
            opencode_core_markdown_stream_update(handle, ptr, len, streaming, &out)
        }
        if Int32(status.rawValue) != 0 {
            if let out {
                opencode_core_string_free(out)
            }
            try checkStatus(status)
        }
        return try takeCoreString(out)
    }

    public func close() {
        lock.lock()
        defer { lock.unlock() }
        if let handle {
            opencode_core_markdown_stream_free(handle)
            self.handle = nil
        }
    }

    deinit {
        if let handle {
            opencode_core_markdown_stream_free(handle)
        }
    }
}

/// Stateful prompt outbox state machine.
public final class PromptOutbox: @unchecked Sendable {
    private let lock = NSLock()
    private var handle: OpaquePointer?

    public init() throws {
        guard let ptr = opencode_core_outbox_new() else {
            throw OpenCodeCoreError.nullResult
        }
        self.handle = ptr
    }

    public func dispatch(commandJson: String) throws -> String {
        lock.lock()
        defer { lock.unlock() }
        guard let handle else {
            throw OpenCodeCoreError.closedHandle
        }
        var out: OpaquePointer?
        let status = withUtf8Bytes(commandJson) { ptr, len in
            opencode_core_outbox_dispatch(handle, ptr, len, &out)
        }
        if Int32(status.rawValue) != 0 {
            if let out {
                opencode_core_string_free(out)
            }
            try checkStatus(status)
        }
        return try takeCoreString(out)
    }

    public func close() {
        lock.lock()
        defer { lock.unlock() }
        if let handle {
            opencode_core_outbox_free(handle)
            self.handle = nil
        }
    }

    deinit {
        if let handle {
            opencode_core_outbox_free(handle)
        }
    }
}

/// Stateful server link / connection lifecycle state machine.
public final class ServerLink: @unchecked Sendable {
    private let lock = NSLock()
    private var handle: OpaquePointer?

    public init() throws {
        guard let ptr = opencode_core_server_link_new() else {
            throw OpenCodeCoreError.nullResult
        }
        self.handle = ptr
    }

    public func dispatch(commandJson: String) throws -> String {
        lock.lock()
        defer { lock.unlock() }
        guard let handle else {
            throw OpenCodeCoreError.closedHandle
        }
        var out: OpaquePointer?
        let status = withUtf8Bytes(commandJson) { ptr, len in
            opencode_core_server_link_dispatch(handle, ptr, len, &out)
        }
        if Int32(status.rawValue) != 0 {
            if let out {
                opencode_core_string_free(out)
            }
            try checkStatus(status)
        }
        return try takeCoreString(out)
    }

    public func close() {
        lock.lock()
        defer { lock.unlock() }
        if let handle {
            opencode_core_server_link_free(handle)
            self.handle = nil
        }
    }

    deinit {
        if let handle {
            opencode_core_server_link_free(handle)
        }
    }
}
