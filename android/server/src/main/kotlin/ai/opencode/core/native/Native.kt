package ai.opencode.core.native

/**
 * Low-level JNI bridge to `libopencode_core.so`.
 *
 * Call [tryLoad] (or check [isAvailable]) before invoking native methods in environments
 * where the Android shared library may be absent (such as host JVM unit tests).
 */
object Native {
    const val ABI: Int = 1

    @Volatile
    private var loadAttempted: Boolean = false

    @Volatile
    private var loaded: Boolean = false

    val isAvailable: Boolean
        get() = tryLoad()

    fun tryLoad(): Boolean {
        if (loadAttempted) return loaded
        synchronized(this) {
            if (loadAttempted) return loaded
            loadAttempted = true
            loaded = try {
                System.loadLibrary("opencode_core")
                abiVersion() == ABI
            } catch (_: UnsatisfiedLinkError) {
                false
            } catch (_: SecurityException) {
                false
            }
            return loaded
        }
    }

    fun load() {
        if (!tryLoad()) {
            throw UnsatisfiedLinkError("opencode_core native library unavailable or ABI mismatch (expected $ABI)")
        }
    }

    external fun abiVersion(): Int
    external fun lastStatus(): Int
    external fun lastError(): String

    external fun normalizeOrigin(input: String): String?
    external fun classifyRoute(input: String): String?
    external fun allowsInsecureHttp(url: String): Boolean
    external fun parsePairingLink(input: String): String?
    external fun serverPersistenceId(profileJson: String): String?
    external fun evaluateRetry(requestJson: String): String?
    external fun mergeTranscript(requestJson: String): String?
    external fun buildTranscriptEntries(requestJson: String): String?
    external fun summarizeToolCall(toolJson: String): String?
    external fun dedupeFileRefs(refsJson: String): String?
    external fun formatModelPrompt(inputJson: String): String?
    external fun parseMarkdown(input: String): String?
    external fun healMarkdownTail(input: String): String?
    external fun highlightCode(code: String, language: String?): String?
    external fun parseUnifiedDiff(patch: String): String?
    external fun diffPreviewLines(patch: String, limit: Int): String?
    external fun rankModels(requestJson: String): String?
    external fun fuzzySearch(requestJson: String): String?
    external fun detectAutocomplete(requestJson: String): String?
    external fun selectCacheEvictions(requestJson: String): String?

    external fun sseNew(maxFrameBytes: Long, requireConnectedFirst: Boolean): Long
    external fun ssePush(handle: Long, chunk: ByteArray): String?
    external fun sseFree(handle: Long)

    external fun batcherNew(flushIntervalMs: Long, maxBatchEvents: Int, bufferCapacity: Int): Long
    external fun batcherSetActiveSession(handle: Long, sessionId: String?): Int
    external fun batcherPush(handle: Long, eventJson: String, nowMs: Long): Int
    external fun batcherShouldFlush(handle: Long, nowMs: Long): Boolean
    external fun batcherDrain(handle: Long, nowMs: Long): String?
    external fun batcherFree(handle: Long)

    external fun markdownStreamNew(): Long
    external fun markdownStreamUpdate(handle: Long, text: String, streaming: Boolean): String?
    external fun markdownStreamFree(handle: Long)

    external fun outboxNew(): Long
    external fun outboxDispatch(handle: Long, commandJson: String): String?
    external fun outboxFree(handle: Long)

    external fun serverLinkNew(): Long
    external fun serverLinkDispatch(handle: Long, commandJson: String): String?
    external fun serverLinkFree(handle: Long)
}
