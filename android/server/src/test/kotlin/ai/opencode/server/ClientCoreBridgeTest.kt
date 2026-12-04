package ai.opencode.server

import ai.opencode.core.native.Native
import ai.opencode.core.native.OpenCodeCore
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class ClientCoreBridgeTest {
    @Test
    fun nativeTryLoadReportsAvailabilityAndAbiCleanly() {
        val loaded = Native.tryLoad()
        assertEquals(loaded, Native.isAvailable)
        assertEquals(loaded, ClientCoreBridge.isNativeAvailable)
        if (loaded) {
            assertEquals(Native.ABI, Native.abiVersion())
            assertEquals(Native.ABI, OpenCodeCore.abiVersion())
        } else {
            assertFalse(Native.isAvailable)
            assertFalse(ClientCoreBridge.isNativeAvailable)
        }
    }

    @Test
    fun bridgeMethodsUseNativeWhenAvailableAndFallBackToNullOtherwise() {
        val retryRequest = CoreEvaluateRetryRequest(
            policy = "request",
            idempotency = "idempotent",
            attempt = 1,
            elapsedMs = 0L,
            outcome = CoreRetryOutcome.HttpStatus(status = 503),
        )
        val diffPatch = "@@ -1,1 +1,1 @@\n-a\n+b\n"

        if (Native.isAvailable) {
            val origin = ClientCoreBridge.normalizeOrigin("http://127.0.0.1:4096")
            assertNotNull(origin)
            assertEquals("http://127.0.0.1:4096", origin?.canonical)
            assertEquals(ConnectionRoute.Loopback, ClientCoreBridge.classifyRoute("http://127.0.0.1:4096"))
            assertEquals(true, ClientCoreBridge.allowsInsecureHttp("http://127.0.0.1:4096"))
            val parsed = ClientCoreBridge.parsePairingLink("opencode://pair?code=abc123&url=http://127.0.0.1:4096")
            assertNotNull(parsed)
            assertEquals("abc123", parsed?.code)
            assertEquals(
                "opencode|http://127.0.0.1:4096",
                ClientCoreBridge.serverPersistenceId(CoreServerProfile(url = "http://127.0.0.1:4096")),
            )
            assertTrue(ClientCoreBridge.evaluateRetry(retryRequest) is CoreRetryDecision.Retry)
            assertNotNull(ClientCoreBridge.parseMarkdown("# Hello"))
            assertEquals("**unclosed**", ClientCoreBridge.healMarkdownTail("**unclosed"))
            assertNotNull(ClientCoreBridge.highlightCode("val x = 1", "kotlin"))
            assertNotNull(ClientCoreBridge.parseUnifiedDiff(diffPatch))
            assertNotNull(ClientCoreBridge.diffPreviewLines(diffPatch, 5))
            assertNotNull(ClientCoreBridge.rankModels(CoreRankModelsRequest(query = "claude", models = emptyList())))
            assertNotNull(ClientCoreBridge.detectAutocomplete(CoreDetectAutocompleteRequest(text = "/help", cursorByte = 5)))
        } else {
            assertNull(ClientCoreBridge.normalizeOrigin("http://127.0.0.1:4096"))
            assertNull(ClientCoreBridge.classifyRoute("http://127.0.0.1:4096"))
            assertNull(ClientCoreBridge.allowsInsecureHttp("http://127.0.0.1:4096"))
            assertNull(ClientCoreBridge.parsePairingLink("opencode://pair?code=abc123&url=http://127.0.0.1:4096"))
            assertNull(ClientCoreBridge.serverPersistenceId(CoreServerProfile(url = "http://127.0.0.1:4096")))
            assertNull(ClientCoreBridge.evaluateRetry(retryRequest))
            assertNull(ClientCoreBridge.parseMarkdown("# Hello"))
            assertNull(ClientCoreBridge.healMarkdownTail("**unclosed"))
            assertNull(ClientCoreBridge.highlightCode("val x = 1", "kotlin"))
            assertNull(ClientCoreBridge.parseUnifiedDiff(diffPatch))
            assertNull(ClientCoreBridge.diffPreviewLines(diffPatch, 5))
            assertNull(ClientCoreBridge.rankModels(CoreRankModelsRequest(query = "claude", models = emptyList())))
            assertNull(ClientCoreBridge.detectAutocomplete(CoreDetectAutocompleteRequest(text = "/help", cursorByte = 5)))
        }
    }

    @Test
    fun routeAndModelRankDecodersMatchRustWireFormat() {
        assertEquals(ConnectionRoute.Loopback, ClientCoreBridge.decodeRoute("loopback"))
        assertEquals(ConnectionRoute.Tailscale, ClientCoreBridge.decodeRoute("tailscale"))
        assertEquals(ConnectionRoute.LocalNetwork, ClientCoreBridge.decodeRoute("local_network"))
        assertEquals(ConnectionRoute.Internet, ClientCoreBridge.decodeRoute("internet"))
        assertNull(ClientCoreBridge.decodeRoute("unknown"))

        val ranked = ClientCoreBridge.decodeRankedModels("[[2,95.5],[0,80.0]]")
        assertEquals(
            listOf(CoreRankedModel(index = 2, score = 95.5), CoreRankedModel(index = 0, score = 80.0)),
            ranked,
        )
    }

    @Test
    fun retryDecisionSerializationMatchesRustTagFormat() {
        val retry = ClientCoreBridge.json.decodeFromString(
            CoreRetryDecision.serializer(),
            """{"kind":"retry","delay_ms":1250,"wait_for_network":true}""",
        )
        assertEquals(CoreRetryDecision.Retry(delayMs = 1250L, waitForNetwork = true), retry)

        val giveUp = ClientCoreBridge.json.decodeFromString(
            CoreRetryDecision.serializer(),
            """{"kind":"give_up","reason":"non-retryable HTTP status 401"}""",
        )
        assertEquals(CoreRetryDecision.GiveUp(reason = "non-retryable HTTP status 401"), giveUp)
    }

    @Test
    fun serverFallbackPathsStayFunctionalOnHostJvm() {
        assertEquals(ConnectionRoute.Loopback, ConnectionRoute.of("http://127.0.0.1:4096"))
        assertEquals(ConnectionRoute.Tailscale, ConnectionRoute.of("http://100.64.0.5:4096"))
        assertEquals(ConnectionRoute.LocalNetwork, ConnectionRoute.of("http://192.168.1.10:4096"))
        assertEquals(ConnectionRoute.Internet, ConnectionRoute.of("https://example.com"))

        val link = OpenCodePairingLink.decode("opencode://pair?code=abc123&url=http://192.168.1.10:4096")
        assertNotNull(link)
        assertEquals("abc123", link?.code)
        assertEquals("http://192.168.1.10:4096", link?.origin)
    }
}
