package ai.opencode.core.native

/**
 * Status codes matching `CoreStatus` in `opencode_core.h`.
 */
enum class CoreStatus(val code: Int) {
    OK(0),
    INVALID_ARGUMENT(1),
    INVALID_JSON(2),
    INVALID_INPUT(3),
    NOT_FOUND(4),
    LIMIT_EXCEEDED(5),
    INTERNAL(6);

    companion object {
        fun fromCode(code: Int): CoreStatus =
            entries.firstOrNull { it.code == code } ?: INTERNAL
    }
}

/**
 * Exception thrown when a native `opencode_core` call fails.
 *
 * The status and error message are captured immediately from the calling thread's
 * thread-local error slots.
 */
class OpenCodeCoreException(
    val status: CoreStatus,
    override val message: String,
) : RuntimeException("${status.name}: $message")

private fun throwLastError(): Nothing {
    val status = CoreStatus.fromCode(Native.lastStatus())
    val message = Native.lastError()
    throw OpenCodeCoreException(status, message)
}

private inline fun requireResult(block: () -> String?): String {
    Native.load()
    return block() ?: throwLastError()
}

private fun checkStatusCode(code: Int) {
    if (code != CoreStatus.OK.code) {
        val status = CoreStatus.fromCode(code)
        val message = Native.lastError()
        throw OpenCodeCoreException(status, message)
    }
}

/**
 * Idiomatic Kotlin facade over the stateless `opencode_core` functions.
 */
object OpenCodeCore {
    fun abiVersion(): Int {
        Native.load()
        return Native.abiVersion()
    }

    fun normalizeOrigin(input: String): String =
        requireResult { Native.normalizeOrigin(input) }

    fun classifyRoute(input: String): String =
        requireResult { Native.classifyRoute(input) }

    fun allowsInsecureHttp(url: String): Boolean {
        Native.load()
        return Native.allowsInsecureHttp(url)
    }

    fun parsePairingLink(input: String): String =
        requireResult { Native.parsePairingLink(input) }

    fun serverPersistenceId(profileJson: String): String =
        requireResult { Native.serverPersistenceId(profileJson) }

    fun evaluateRetry(requestJson: String): String =
        requireResult { Native.evaluateRetry(requestJson) }

    fun mergeTranscript(requestJson: String): String =
        requireResult { Native.mergeTranscript(requestJson) }

    fun buildTranscriptEntries(requestJson: String): String =
        requireResult { Native.buildTranscriptEntries(requestJson) }

    fun summarizeToolCall(toolJson: String): String =
        requireResult { Native.summarizeToolCall(toolJson) }

    fun dedupeFileRefs(refsJson: String): String =
        requireResult { Native.dedupeFileRefs(refsJson) }

    fun formatModelPrompt(inputJson: String): String =
        requireResult { Native.formatModelPrompt(inputJson) }

    fun parseMarkdown(input: String): String =
        requireResult { Native.parseMarkdown(input) }

    fun healMarkdownTail(input: String): String =
        requireResult { Native.healMarkdownTail(input) }

    fun highlightCode(code: String, language: String? = null): String =
        requireResult { Native.highlightCode(code, language) }

    fun parseUnifiedDiff(patch: String): String =
        requireResult { Native.parseUnifiedDiff(patch) }

    fun diffPreviewLines(patch: String, limit: Int): String =
        requireResult { Native.diffPreviewLines(patch, limit) }

    fun rankModels(requestJson: String): String =
        requireResult { Native.rankModels(requestJson) }

    fun fuzzySearch(requestJson: String): String =
        requireResult { Native.fuzzySearch(requestJson) }

    fun detectAutocomplete(requestJson: String): String =
        requireResult { Native.detectAutocomplete(requestJson) }

    fun selectCacheEvictions(requestJson: String): String =
        requireResult { Native.selectCacheEvictions(requestJson) }
}

/**
 * Stateful Server-Sent Events decoder handle. Must be closed when no longer needed.
 */
class SseDecoder(
    maxFrameBytes: Long = 1_048_576L,
    requireConnectedFirst: Boolean = false,
) : AutoCloseable {
    private val lock = Any()
    @Volatile
    private var handle: Long

    init {
        Native.load()
        val ptr = Native.sseNew(maxFrameBytes, requireConnectedFirst)
        if (ptr == 0L) throwLastError()
        handle = ptr
    }

    fun push(chunk: ByteArray): String = synchronized(lock) {
        val h = requireOpen()
        Native.ssePush(h, chunk) ?: throwLastError()
    }

    fun push(chunk: String): String = push(chunk.toByteArray(Charsets.UTF_8))

    override fun close() = synchronized(lock) {
        val h = handle
        if (h != 0L) {
            handle = 0L
            Native.sseFree(h)
        }
    }

    private fun requireOpen(): Long {
        val h = handle
        if (h == 0L) {
            throw OpenCodeCoreException(CoreStatus.INVALID_ARGUMENT, "SseDecoder has been closed")
        }
        return h
    }
}

/**
 * Stateful event batcher handle. Must be closed when no longer needed.
 */
class EventBatcher(
    flushIntervalMs: Long,
    maxBatchEvents: Int,
    bufferCapacity: Int,
) : AutoCloseable {
    private val lock = Any()
    @Volatile
    private var handle: Long

    init {
        Native.load()
        val ptr = Native.batcherNew(flushIntervalMs, maxBatchEvents, bufferCapacity)
        if (ptr == 0L) throwLastError()
        handle = ptr
    }

    fun setActiveSession(sessionId: String?) = synchronized(lock) {
        val h = requireOpen()
        val status = Native.batcherSetActiveSession(h, sessionId)
        checkStatusCode(status)
    }

    fun push(eventJson: String, nowMs: Long): Int = synchronized(lock) {
        val h = requireOpen()
        val outcome = Native.batcherPush(h, eventJson, nowMs)
        if (outcome < 0) throwLastError()
        outcome
    }

    fun shouldFlush(nowMs: Long): Boolean = synchronized(lock) {
        val h = handle
        if (h == 0L) return@synchronized false
        Native.batcherShouldFlush(h, nowMs)
    }

    fun drain(nowMs: Long): String = synchronized(lock) {
        val h = requireOpen()
        Native.batcherDrain(h, nowMs) ?: throwLastError()
    }

    override fun close() = synchronized(lock) {
        val h = handle
        if (h != 0L) {
            handle = 0L
            Native.batcherFree(h)
        }
    }

    private fun requireOpen(): Long {
        val h = handle
        if (h == 0L) {
            throw OpenCodeCoreException(CoreStatus.INVALID_ARGUMENT, "EventBatcher has been closed")
        }
        return h
    }
}

/**
 * Incremental streaming Markdown parser handle. Must be closed when no longer needed.
 */
class MarkdownStream : AutoCloseable {
    private val lock = Any()
    @Volatile
    private var handle: Long

    init {
        Native.load()
        val ptr = Native.markdownStreamNew()
        if (ptr == 0L) throwLastError()
        handle = ptr
    }

    fun update(text: String, streaming: Boolean): String = synchronized(lock) {
        val h = requireOpen()
        Native.markdownStreamUpdate(h, text, streaming) ?: throwLastError()
    }

    override fun close() = synchronized(lock) {
        val h = handle
        if (h != 0L) {
            handle = 0L
            Native.markdownStreamFree(h)
        }
    }

    private fun requireOpen(): Long {
        val h = handle
        if (h == 0L) {
            throw OpenCodeCoreException(CoreStatus.INVALID_ARGUMENT, "MarkdownStream has been closed")
        }
        return h
    }
}

/**
 * Stateful prompt outbox state machine handle. Must be closed when no longer needed.
 */
class PromptOutbox : AutoCloseable {
    private val lock = Any()
    @Volatile
    private var handle: Long

    init {
        Native.load()
        val ptr = Native.outboxNew()
        if (ptr == 0L) throwLastError()
        handle = ptr
    }

    fun dispatch(commandJson: String): String = synchronized(lock) {
        val h = requireOpen()
        Native.outboxDispatch(h, commandJson) ?: throwLastError()
    }

    override fun close() = synchronized(lock) {
        val h = handle
        if (h != 0L) {
            handle = 0L
            Native.outboxFree(h)
        }
    }

    private fun requireOpen(): Long {
        val h = handle
        if (h == 0L) {
            throw OpenCodeCoreException(CoreStatus.INVALID_ARGUMENT, "PromptOutbox has been closed")
        }
        return h
    }
}

/**
 * Stateful server link state machine handle. Must be closed when no longer needed.
 */
class ServerLink : AutoCloseable {
    private val lock = Any()
    @Volatile
    private var handle: Long

    init {
        Native.load()
        val ptr = Native.serverLinkNew()
        if (ptr == 0L) throwLastError()
        handle = ptr
    }

    fun dispatch(commandJson: String): String = synchronized(lock) {
        val h = requireOpen()
        Native.serverLinkDispatch(h, commandJson) ?: throwLastError()
    }

    override fun close() = synchronized(lock) {
        val h = handle
        if (h != 0L) {
            handle = 0L
            Native.serverLinkFree(h)
        }
    }

    private fun requireOpen(): Long {
        val h = handle
        if (h == 0L) {
            throw OpenCodeCoreException(CoreStatus.INVALID_ARGUMENT, "ServerLink has been closed")
        }
        return h
    }
}
