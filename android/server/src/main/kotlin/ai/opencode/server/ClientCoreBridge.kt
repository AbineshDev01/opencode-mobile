package ai.opencode.server

import ai.opencode.core.native.Native
import ai.opencode.core.native.OpenCodeCore
import ai.opencode.core.native.OpenCodeCoreException
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.builtins.ListSerializer
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.double
import kotlinx.serialization.json.int
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonPrimitive

/**
 * Typed Kotlin bridge over [OpenCodeCore] JNI calls.
 *
 * Every method returns `null` when `libopencode_core.so` is unavailable (such as under host
 * JVM unit tests) or when the native call rejects the input, allowing callers to fall back
 * cleanly to pure-Kotlin implementations.
 */
object ClientCoreBridge {
    internal val json = Json {
        ignoreUnknownKeys = true
        explicitNulls = false
        encodeDefaults = true
        classDiscriminator = "kind"
    }

    val isNativeAvailable: Boolean
        get() = Native.isAvailable

    private inline fun <T> withNative(block: () -> T): T? {
        if (!Native.isAvailable) return null
        return try {
            block()
        } catch (_: OpenCodeCoreException) {
            null
        } catch (_: UnsatisfiedLinkError) {
            null
        } catch (_: IllegalArgumentException) {
            null
        }
    }

    fun parsePairingLink(input: String): CorePairingLink? = withNative {
        json.decodeFromString(CorePairingLink.serializer(), OpenCodeCore.parsePairingLink(input))
    }

    fun normalizeOrigin(input: String): CoreParsedOrigin? = withNative {
        json.decodeFromString(CoreParsedOrigin.serializer(), OpenCodeCore.normalizeOrigin(input))
    }

    fun classifyRoute(input: String): ConnectionRoute? = withNative {
        val raw = json.decodeFromString<String>(OpenCodeCore.classifyRoute(input))
        decodeRoute(raw)
    }

    internal fun decodeRoute(raw: String): ConnectionRoute? = when (raw) {
        "loopback" -> ConnectionRoute.Loopback
        "tailscale" -> ConnectionRoute.Tailscale
        "local_network" -> ConnectionRoute.LocalNetwork
        "internet" -> ConnectionRoute.Internet
        else -> null
    }

    fun allowsInsecureHttp(url: String): Boolean? = withNative {
        OpenCodeCore.allowsInsecureHttp(url)
    }

    fun serverPersistenceId(profile: CoreServerProfile): String? = withNative {
        val payload = json.encodeToString(CoreServerProfile.serializer(), profile)
        OpenCodeCore.serverPersistenceId(payload)
    }

    fun evaluateRetry(request: CoreEvaluateRetryRequest): CoreRetryDecision? = withNative {
        val payload = json.encodeToString(CoreEvaluateRetryRequest.serializer(), request)
        json.decodeFromString(CoreRetryDecision.serializer(), OpenCodeCore.evaluateRetry(payload))
    }

    fun parseMarkdown(input: String): JsonArray? = withNative {
        json.parseToJsonElement(OpenCodeCore.parseMarkdown(input)).jsonArray
    }

    fun healMarkdownTail(input: String): String? = withNative {
        OpenCodeCore.healMarkdownTail(input)
    }

    fun highlightCode(code: String, language: String? = null): CoreHighlightResult? = withNative {
        json.decodeFromString(CoreHighlightResult.serializer(), OpenCodeCore.highlightCode(code, language))
    }

    fun parseUnifiedDiff(patch: String): List<CoreFileDiff>? = withNative {
        json.decodeFromString(ListSerializer(CoreFileDiff.serializer()), OpenCodeCore.parseUnifiedDiff(patch))
    }

    fun diffPreviewLines(patch: String, limit: Int): List<CoreDiffLine>? = withNative {
        json.decodeFromString(ListSerializer(CoreDiffLine.serializer()), OpenCodeCore.diffPreviewLines(patch, limit))
    }

    fun rankModels(request: CoreRankModelsRequest): List<CoreRankedModel>? = withNative {
        val payload = json.encodeToString(CoreRankModelsRequest.serializer(), request)
        decodeRankedModels(OpenCodeCore.rankModels(payload))
    }

    internal fun decodeRankedModels(rawJson: String): List<CoreRankedModel> {
        val array = json.parseToJsonElement(rawJson).jsonArray
        return array.mapNotNull { entry ->
            val pair = entry.jsonArray
            if (pair.size < 2) return@mapNotNull null
            CoreRankedModel(
                index = pair[0].jsonPrimitive.int,
                score = pair[1].jsonPrimitive.double,
            )
        }
    }

    fun detectAutocomplete(request: CoreDetectAutocompleteRequest): CoreDetectedTrigger? = withNative {
        val payload = json.encodeToString(CoreDetectAutocompleteRequest.serializer(), request)
        val raw = OpenCodeCore.detectAutocomplete(payload)
        val element = json.parseToJsonElement(raw)
        if (element is JsonNull) null
        else json.decodeFromJsonElement(CoreDetectedTrigger.serializer(), element)
    }
}

@Serializable
data class CorePairingLink(
    val code: String,
    val urls: List<String>,
    val name: String? = null,
)

@Serializable
data class CoreParsedOrigin(
    val scheme: String,
    val host: String,
    val port: Int? = null,
    val canonical: String,
)

@Serializable
data class CoreCustomHeader(
    val name: String,
    val value: String,
)

@Serializable
data class CoreServerProfile(
    val url: String,
    val username: String = "opencode",
    val password: String? = null,
    @SerialName("alternate_urls")
    val alternateUrls: List<String> = emptyList(),
    @SerialName("preferred_urls")
    val preferredUrls: List<String> = emptyList(),
    val name: String? = null,
    val headers: List<CoreCustomHeader> = emptyList(),
)

@Serializable
sealed interface CoreRetryOutcome {
    @Serializable
    @SerialName("http_status")
    data class HttpStatus(
        val status: Int,
        @SerialName("retry_after_ms")
        val retryAfterMs: Long? = null,
    ) : CoreRetryOutcome

    @Serializable
    @SerialName("transport")
    data class Transport(
        val failure: String,
    ) : CoreRetryOutcome
}

@Serializable
data class CoreEvaluateRetryRequest(
    val policy: String,
    val idempotency: String,
    val attempt: Int,
    @SerialName("slow_attempt")
    val slowAttempt: Int? = null,
    @SerialName("elapsed_ms")
    val elapsedMs: Long,
    val offline: Boolean = false,
    val outcome: CoreRetryOutcome,
    @SerialName("jitter_unit")
    val jitterUnit: Double = 0.5,
)

@Serializable
sealed interface CoreRetryDecision {
    @Serializable
    @SerialName("retry")
    data class Retry(
        @SerialName("delay_ms")
        val delayMs: Long,
        @SerialName("wait_for_network")
        val waitForNetwork: Boolean,
    ) : CoreRetryDecision

    @Serializable
    @SerialName("give_up")
    data class GiveUp(
        val reason: String,
    ) : CoreRetryDecision
}

@Serializable
data class CoreHighlightToken(
    val start: Int,
    val end: Int,
    val kind: String,
)

@Serializable
data class CoreHighlightResult(
    val tokens: List<CoreHighlightToken>,
    @SerialName("truncated_at")
    val truncatedAt: Int? = null,
)

@Serializable
data class CoreDiffLine(
    val kind: String,
    @SerialName("old_line")
    val oldLine: Int? = null,
    @SerialName("new_line")
    val newLine: Int? = null,
    val text: String,
)

@Serializable
data class CoreDiffHunk(
    val header: String,
    @SerialName("old_start")
    val oldStart: Int,
    @SerialName("old_count")
    val oldCount: Int,
    @SerialName("new_start")
    val newStart: Int,
    @SerialName("new_count")
    val newCount: Int,
    val lines: List<CoreDiffLine>,
)

@Serializable
data class CoreFileDiff(
    @SerialName("old_path")
    val oldPath: String? = null,
    @SerialName("new_path")
    val newPath: String? = null,
    val additions: Int,
    val deletions: Int,
    val hunks: List<CoreDiffHunk>,
)

@Serializable
data class CoreModelInfo(
    val id: String,
    @SerialName("catalog_id")
    val catalogId: String? = null,
    val name: String,
    @SerialName("provider_id")
    val providerId: String,
    @SerialName("provider_title")
    val providerTitle: String? = null,
    @SerialName("canonical_provider")
    val canonicalProvider: String? = null,
    @SerialName("context_limit")
    val contextLimit: Long? = null,
    @SerialName("output_limit")
    val outputLimit: Long? = null,
    val reasoning: Boolean = false,
    val hidden: Boolean = false,
)

@Serializable
data class CoreRankModelsRequest(
    val query: String,
    val models: List<CoreModelInfo>,
    val limit: Int = 50,
)

@Serializable
data class CoreRankedModel(
    val index: Int,
    val score: Double,
)

@Serializable
data class CoreDetectAutocompleteRequest(
    val text: String,
    @SerialName("cursor_byte")
    val cursorByte: Int,
    @SerialName("committed_ranges")
    val committedRanges: List<List<Int>> = emptyList(),
)

@Serializable
data class CoreDetectedTrigger(
    val kind: String,
    val query: String,
    @SerialName("replace_start")
    val replaceStart: Int,
    @SerialName("replace_end")
    val replaceEnd: Int,
)
