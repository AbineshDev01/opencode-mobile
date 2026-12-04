package ai.opencode.server

import ai.opencode.core.dependencies.TestClock
import ai.opencode.core.native.EventBatcher as RustEventBatcher
import ai.opencode.core.native.Native
import ai.opencode.core.native.OpenCodeCore
import ai.opencode.server.OpenCodeLiveContentEvent.ReasoningDelta
import ai.opencode.server.OpenCodeLiveContentEvent.ReasoningStarted
import ai.opencode.server.OpenCodeLiveContentEvent.TextDelta
import ai.opencode.server.OpenCodeLiveContentEvent.TextStarted
import ai.opencode.server.OpenCodeLiveContentEvent.ToolInputDelta
import ai.opencode.server.model.ModelProviderGroup
import ai.opencode.server.model.ModelSearch
import ai.opencode.server.model.OpenCodeModel
import ai.opencode.server.model.trimmedWhitespace
import ai.opencode.server.retry.RequestIdempotency
import ai.opencode.server.retry.RetryBackoff
import ai.opencode.server.retry.RetryPolicy
import ai.opencode.server.retry.RetryVerdict
import ai.opencode.server.retry.TransportFailure
import ai.opencode.server.retry.retryVerdict
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Assume.assumeTrue
import org.junit.Test
import java.util.Base64
import kotlin.time.Duration.Companion.milliseconds

/**
 * Differential parity tests comparing Android's pure-Kotlin implementations directly against
 * `client-core-rs` over real host JNI (`libopencode_core.so`).
 *
 * Run with:
 * `-Djava.library.path=<client-core-rs>/target/release -Dopencode.requireNativeCore=true`
 */
class ClientCoreParityTest {
    private val json = Json { ignoreUnknownKeys = true }

    private fun requireNative() {
        val required = System.getProperty("opencode.requireNativeCore")?.equals("true", ignoreCase = true) == true
        if (required) {
            assertTrue(
                "opencode.requireNativeCore=true but Native.isAvailable is false " +
                    "(java.library.path=${System.getProperty("java.library.path")})",
                Native.isAvailable,
            )
            assertEquals("Native ABI version mismatch", Native.ABI, Native.abiVersion())
        } else {
            assumeTrue("Native libopencode_core.so not loaded; skipping JNI parity test", Native.isAvailable)
        }
    }

    /**
     * Invokes `OpenCodePairingLink.Companion`'s pure-Kotlin decoder directly via reflection,
     * bypassing the `ClientCoreBridge.parsePairingLink` short-circuit in `decode()`.
     */
    private fun decodePairingPureKotlin(text: String): OpenCodePairingLink? {
        val companion = OpenCodePairingLink.Companion
        val cls = companion::class.java
        val decodePayload = cls.getDeclaredMethod("decodePayload", String::class.java).apply { isAccessible = true }
        val decodeDeepLink = cls.getDeclaredMethod("decodeDeepLink", String::class.java).apply { isAccessible = true }
        val decodePairPage = cls.getDeclaredMethod("decodePairPage", String::class.java).apply { isAccessible = true }
        val decodeLink = cls.getDeclaredMethod("decodeLink", String::class.java).apply { isAccessible = true }
        val payloadClass = Class.forName("ai.opencode.server.OpenCodePairingLink\$Companion\$Payload")
        val validatedLink = cls.getDeclaredMethod("validatedLink", payloadClass).apply { isAccessible = true }

        val trimmed = text.trimmedWhitespace()
        if (trimmed.startsWith("{")) {
            val payload = decodePayload.invoke(companion, trimmed) ?: return null
            return validatedLink.invoke(companion, payload) as OpenCodePairingLink?
        }
        val deep = decodeDeepLink.invoke(companion, trimmed)
        if (deep != null) {
            return validatedLink.invoke(companion, deep) as OpenCodePairingLink?
        }
        val page = decodePairPage.invoke(companion, trimmed)
        if (page != null) {
            return validatedLink.invoke(companion, page) as OpenCodePairingLink?
        }
        return decodeLink.invoke(companion, trimmed) as OpenCodePairingLink?
    }

    private fun decodePairingRust(text: String): OpenCodePairingLink? {
        val parsed = ClientCoreBridge.parsePairingLink(text) ?: return null
        val first = parsed.urls.firstOrNull() ?: return null
        return OpenCodePairingLink(
            origin = first,
            code = parsed.code,
            alternateOrigins = parsed.urls.drop(1),
            name = parsed.name?.trimmedWhitespace()?.ifEmpty { null },
        )
    }

    private fun pairPageLink(payloadJson: String, padded: Boolean = false, trailingSlash: Boolean = false): String {
        val encoder = if (padded) Base64.getUrlEncoder() else Base64.getUrlEncoder().withoutPadding()
        val path = if (trailingSlash) "/pair/" else "/pair"
        return "https://opencode.ai$path#" + encoder.encodeToString(payloadJson.toByteArray(Charsets.UTF_8))
    }

    private fun assertNoMismatches(category: String, totalChecked: Int, mismatches: List<String>) {
        if (mismatches.isNotEmpty()) {
            fail(
                "[$category] ${mismatches.size}/$totalChecked discrepancies between Kotlin and Rust JNI:\n" +
                    mismatches.joinToString("\n"),
            )
        }
    }

    @Test
    fun nativeCoreIsActuallyLoadedAndAbiMatches() {
        requireNative()
        assertTrue(Native.isAvailable)
        assertTrue(ClientCoreBridge.isNativeAvailable)
        assertEquals(Native.ABI, Native.abiVersion())
        assertEquals(Native.ABI, OpenCodeCore.abiVersion())
    }

    @Test
    fun parityPairingLinkDecode() {
        requireNative()
        val validJson = """{"code":"Ab3_x-9Q","urls":["https://abc.opentunnel.xyz","http://192.168.1.10:4096"]}"""
        val cases = listOf(
            // (a) JSON payloads
            "json_basic" to validJson,
            "json_with_name_trimmed" to """{"code":"Ab3_x-9Q","urls":["https://box.example"],"name":" Anomaly Box "}""",
            "json_blank_name" to """{"code":"Ab3_x-9Q","urls":["https://box.example"],"name":"   "}""",
            "json_schemeless_url" to """{"code":"Ab3_x-9Q","urls":["192.168.1.10:4096"]}""",
            "json_multiple_trailing_slashes" to """{"code":"Ab3_x-9Q","urls":["http://192.168.1.10:4096///"]}""",
            "json_code_with_whitespace" to """{"code":" Ab3_x-9Q ","urls":["https://box.example"]}""",
            "json_invalid_code_slash" to """{"code":"ab/c","urls":["http://192.168.1.10:4096"]}""",
            "json_empty_urls" to """{"code":"abc","urls":[]}""",
            "json_bad_scheme" to """{"code":"abc","urls":["ftp://192.168.1.10:4096"]}""",
            "json_with_path" to """{"code":"abc","urls":["https://box.example/api"]}""",
            "json_with_creds" to """{"code":"abc","urls":["http://user:pass@192.168.1.10:4096"]}""",
            "json_with_query" to """{"code":"abc","urls":["http://192.168.1.10:4096?x=1"]}""",
            // (b) Pair page https://opencode.ai/pair#... with and without trailing slash
            "pair_page_unpadded" to pairPageLink(validJson, padded = false),
            "pair_page_padded" to pairPageLink(validJson, padded = true),
            "pair_page_trailing_slash" to ("  " + pairPageLink(validJson, trailingSlash = true) + "\n"),
            "pair_page_http_rejected" to pairPageLink(validJson).replace("https://", "http://"),
            "pair_page_query_rejected" to pairPageLink(validJson).replace("/pair#", "/pair?x=1#"),
            "pair_page_empty_frag" to "https://opencode.ai/pair#",
            "pair_page_bad_base64" to "https://opencode.ai/pair#not*base64",
            // (c) All 4 deep-link routes including path code, strict allowlist, + preserved, rejections
            "deep_opencode_pair" to "opencode://pair?code=Ab3_x-9Q&url=https://mini.ts.net:4196",
            "deep_opencode_connect" to "opencode://connect?code=Ab3_x-9Q&url=https://mini.ts.net:4196",
            "deep_opencode_ios_pair_multi" to "opencode-ios://pair?code=Ab3_x-9Q&url=http://192.168.1.10:4196&url=https://mini.ts.net:4196/",
            "deep_opencode_ios_connect_query_code" to "opencode-ios://connect?code=Ab3_x-9Q&url=https://mini.ts.net:4196",
            "deep_opencode_pair_path_code" to "opencode://pair/Ab3_x-9Q?url=https://mini.ts.net:4196",
            "deep_opencode_connect_path_code" to "opencode://connect/Ab3_x-9Q?url=https://mini.ts.net:4196",
            "deep_opencode_ios_pair_path_code" to "opencode-ios://pair/Ab3_x-9Q?url=https://mini.ts.net:4196",
            "deep_opencode_ios_connect_path_code" to "opencode-ios://connect/Ab3_x-9Q?urls=%5B%22https%3A%2F%2Fmini.ts.net%3A4196%22%5D",
            "deep_plus_in_name" to "opencode://pair?code=abc&url=https://box.example&name=C++%20Box",
            "deep_duplicate_name" to "opencode-ios://pair?code=abc&url=https://box.example&name=A&name=B",
            "deep_duplicate_code" to "opencode-ios://pair?code=abc&code=def&url=https://box.example",
            "deep_unknown_param_label" to "opencode-ios://pair?code=abc&url=https://box.example&name=A&label=B",
            "deep_cred_password" to "opencode://pair?code=Ab3_x-9Q&url=https://mini.ts.net:4196&password=pw",
            "deep_cred_username" to "opencode://pair?code=Ab3_x-9Q&url=https://mini.ts.net:4196&username=opencode",
            "deep_cred_token" to "opencode://pair?code=Ab3_x-9Q&url=https://mini.ts.net:4196&token=tok",
            "deep_empty_fragment" to "opencode://pair?code=abc&url=https://box.example#",
            "deep_nonempty_fragment" to "opencode://pair?code=abc&url=https://box.example#frag",
            "deep_empty_urls_array_with_valid_url" to "opencode://pair?code=abc&url=https://box.example&urls=%5B%5D",
            "deep_user_info_authority" to "opencode://user:pass@pair?code=abc&url=https://box.example",
            "deep_port_authority" to "opencode://pair:4096?code=abc&url=https://box.example",
            // (d) Direct /auth/connect/<code>
            "connect_basic" to "https://opencode.abc.opentunnel.xyz/auth/connect/Ab3_x-9Q",
            "connect_trailing_slash" to "https://opencode.abc.opentunnel.xyz/auth/connect/Ab3_x-9Q/",
            "connect_with_query" to "https://opencode.abc.opentunnel.xyz/auth/connect/Ab3_x-9Q?extra=1",
            "connect_with_frag" to "https://opencode.abc.opentunnel.xyz/auth/connect/Ab3_x-9Q#frag",
            "connect_bad_code" to "https://opencode.abc.opentunnel.xyz/auth/connect/bad!code",
            "connect_percent_encoded_code" to "https://opencode.abc.opentunnel.xyz/auth/connect/abc%2D123",
        )

        val mismatches = mutableListOf<String>()
        for ((label, input) in cases) {
            val kt = decodePairingPureKotlin(input)
            val rs = decodePairingRust(input)
            if (kt != rs) {
                mismatches += "  - $label | input=$input | Kotlin=$kt | Rust=$rs"
            }
        }
        assertNoMismatches("OpenCodePairingLink.decode vs parsePairingLink", cases.size, mismatches)

        // Verify '+' is explicitly preserved in name and Rust canonicalizes default ports/case and rejects empty port
        val plusDecoded = decodePairingRust("opencode://pair?code=abc&url=https://box.example&name=C++%20Box")
        assertEquals("C++ Box", plusDecoded?.name)

        val canonicalized = decodePairingRust("""{"code":"Ab3_x-9Q","urls":["https://Box.Example:443","http://192.168.1.10:80/"]}""")
        assertEquals(
            OpenCodePairingLink(
                origin = "https://box.example",
                code = "Ab3_x-9Q",
                alternateOrigins = listOf("http://192.168.1.10"),
                name = null,
            ),
            canonicalized,
        )
        assertNull(decodePairingRust("""{"code":"abc","urls":["http://box.example:"]}"""))
    }

    @Test
    fun parityServerPersistenceIdAndCandidateUrls() {
        requireNative()
        val profiles = listOf(
            "basic_default_user" to OpenCodeServer(url = "http://192.168.1.5:4096", username = "opencode", password = ""),
            "empty_username" to OpenCodeServer(url = "http://localhost:4096", username = "", password = ""),
            "whitespace_username" to OpenCodeServer(url = "http://localhost:4096", username = "  ", password = ""),
            "custom_username" to OpenCodeServer(url = "https://box.example", username = "kit", password = "pw"),
            "with_alternates_unsorted" to OpenCodeServer(
                url = "https://z.example",
                username = "opencode",
                password = "secret",
                alternateURLs = listOf("http://192.168.1.5:4096", "https://a.example"),
            ),
            "duplicate_alternates" to OpenCodeServer(
                url = "http://192.168.1.5:4096",
                username = "opencode",
                password = "",
                alternateURLs = listOf("http://192.168.1.5:4096", "https://box.example"),
            ),
        )

        val mismatches = mutableListOf<String>()
        for ((label, server) in profiles) {
            val ktId = server.persistenceID
            val rsId = ClientCoreBridge.serverPersistenceId(
                CoreServerProfile(
                    url = server.url,
                    username = server.username,
                    password = server.password.ifEmpty { null },
                    alternateUrls = server.alternateURLs,
                    preferredUrls = server.preferredURLs,
                    name = server.name,
                    headers = server.headers.map { CoreCustomHeader(it.name, it.value) },
                ),
            )
            if (ktId != rsId) {
                mismatches += "  - $label | server=(url=${server.url}, user='${server.username}', alts=${server.alternateURLs}) | Kotlin=$ktId | Rust=$rsId"
            }
        }
        assertNoMismatches("OpenCodeServer.persistenceID vs serverPersistenceId", profiles.size, mismatches)

        // Explicitly assert leading pipe preserved for empty username
        assertEquals(
            "|http://localhost:4096",
            ClientCoreBridge.serverPersistenceId(CoreServerProfile(url = "http://localhost:4096", username = "")),
        )
        // And canonicalization of default ports / host case / trailing slashes in Rust profile IDs
        assertEquals(
            "opencode|http://192.168.1.5|https://box.example",
            ClientCoreBridge.serverPersistenceId(
                CoreServerProfile(
                    url = "https://Box.Example:443/",
                    username = "opencode",
                    alternateUrls = listOf("http://192.168.1.5:80/", "https://box.example"),
                ),
            ),
        )
    }

    @Test
    fun parityNormalizeOrigin() {
        requireNative()
        val expectedValid = listOf(
            "http://127.0.0.1:4096" to "http://127.0.0.1:4096",
            "https://Example.COM:443" to "https://example.com",
            "https://Example.COM" to "https://example.com",
            "http://192.168.1.10:80/" to "http://192.168.1.10",
            "http://[::1]:4096" to "http://[::1]:4096",
            "https://[2001:0db8::1]:443/" to "https://[2001:db8::1]",
            "example.com:4096" to "http://example.com:4096",
        )
        for ((input, expected) in expectedValid) {
            assertEquals("normalizeOrigin($input)", expected, ClientCoreBridge.normalizeOrigin(input)?.canonical)
        }

        val expectedRejected = listOf(
            "https://example.com/api?a=1",
            "http://user:pass@example.com:4096",
            "ftp://example.com",
            "http://01.2.3.4:4096",
        )
        for (input in expectedRejected) {
            assertNull("normalizeOrigin($input) should reject", ClientCoreBridge.normalizeOrigin(input))
        }
    }

    @Test
    fun parityConnectionRouteClassification() {
        requireNative()
        val sharedUrls = listOf(
            "http://127.0.0.1:4096",
            "http://127.255.0.1:4096",
            "http://[::1]:4096",
            "http://localhost:4096",
            "http://100.64.0.1:4096",
            "http://100.127.255.254:4096",
            "http://100.128.0.1:4096",
            "http://[fd7a:115c:a1e0::1]:4096",
            "http://box.tail1234.ts.net:4096",
            "http://10.0.0.1:4096",
            "http://172.16.0.1:4096",
            "http://172.32.0.1:4096",
            "http://192.168.1.10:4096",
            "http://169.254.1.1:4096",
            "http://[fc00::1]:4096",
            "http://[fe80::1%25en0]:4096",
            "http://[::ffff:192.168.1.10]:4096",
            "http://[::ffff:100.64.0.5]:4096",
            "http://[::ffff:127.0.0.1]:4096",
            "http://macbook.local:4096",
            "http://foo.netbird.evil.com:4096",
            "http://mybox:4096",
            "https://example.com",
            "http://8.8.8.8:4096",
        )

        val mismatches = mutableListOf<String>()
        for (url in sharedUrls) {
            // Pure-Kotlin route logic (bypassing ClientCoreBridge in ConnectionRoute.of)
            val ktRoute = HostAddress.ofUrl(url)?.route ?: ConnectionRoute.Internet
            val rsRoute = ClientCoreBridge.classifyRoute(url)
            if (ktRoute != rsRoute) {
                mismatches += "  - url=$url | Kotlin(HostAddress.ofUrl.route)=$ktRoute | Rust(classifyRoute)=$rsRoute"
            }
        }
        assertNoMismatches("ConnectionRoute (Kotlin HostAddress vs Rust classifyRoute)", sharedUrls.size, mismatches)

        // Rust extended overlay, RFC 6761, trailing-dot, bare host, and credential rejection rules
        assertEquals(ConnectionRoute.Loopback, ClientCoreBridge.classifyRoute("http://sub.localhost:4096"))
        assertEquals(ConnectionRoute.Tailscale, ClientCoreBridge.classifyRoute("http://box.tail1234.ts.net.:4096"))
        assertEquals(ConnectionRoute.LocalNetwork, ClientCoreBridge.classifyRoute("http://macbook.local.:4096"))
        assertEquals(ConnectionRoute.LocalNetwork, ClientCoreBridge.classifyRoute("http://box.home.arpa:4096"))
        assertEquals(ConnectionRoute.LocalNetwork, ClientCoreBridge.classifyRoute("http://box.internal:4096"))
        assertEquals(ConnectionRoute.LocalNetwork, ClientCoreBridge.classifyRoute("http://box.netbird.cloud:4096"))
        assertEquals(ConnectionRoute.LocalNetwork, ClientCoreBridge.classifyRoute("http://box.netbird.selfhosted:4096"))
        assertEquals(ConnectionRoute.Internet, ClientCoreBridge.classifyRoute("http://foo.netbird.evil.com:4096"))
        assertEquals(ConnectionRoute.Loopback, ClientCoreBridge.classifyRoute("127.0.0.1"))
        assertNull(ClientCoreBridge.classifyRoute("http://user:pass@192.168.1.10:4096"))
    }

    @Test
    fun parityAllowsInsecureHttp() {
        requireNative()
        // Compare TransportSecurity.allowsInsecureHTTP(host) against Rust allowsInsecureHttp("http://<host>:4096")
        val hosts = listOf(
            "127.0.0.1",
            "[::1]",
            "localhost",
            "10.0.0.5",
            "172.16.0.5",
            "172.32.0.5",
            "192.168.1.10",
            "169.254.1.1",
            "100.64.0.5",
            "100.128.0.5",
            "[fd7a:115c:a1e0::1]",
            "[fc00::1]",
            "[fe80::1]",
            "[2001:db8::1]",
            "mybox",
            "mybox.",
            "macbook.local",
            "macbook.local.",
            "box.ts.net",
            "ts.net",
            "box.netbird.cloud",
            "netbird.cloud",
            "box.netbird.selfhosted",
            "netbird.selfhosted",
            "foo.netbird.evil.com",
            "box.home.arpa",
            "home.arpa",
            "box.internal",
            "internal",
            "example.com",
            "8.8.8.8",
        )

        val mismatches = mutableListOf<String>()
        for (host in hosts) {
            val ktAllowed = TransportSecurity.allowsInsecureHTTP(host)
            val httpUrl = "http://$host:4096"
            val rsAllowed = ClientCoreBridge.allowsInsecureHttp(httpUrl)
            if (ktAllowed != rsAllowed) {
                mismatches += "  - host=$host (url=$httpUrl) | Kotlin(TransportSecurity)=$ktAllowed | Rust(allowsInsecureHttp)=$rsAllowed"
            }
        }
        assertNoMismatches("TransportSecurity.allowsInsecureHTTP vs allowsInsecureHttp", hosts.size, mismatches)

        // Explicit assertions on critical security fixes
        assertEquals(false, ClientCoreBridge.allowsInsecureHttp("http://foo.netbird.evil.com:4096"))
        assertEquals(false, TransportSecurity.allowsInsecureHTTP("foo.netbird.evil.com"))
        assertEquals(true, ClientCoreBridge.allowsInsecureHttp("http://mybox:4096"))
        assertEquals(true, TransportSecurity.allowsInsecureHTTP("mybox"))
        assertEquals(true, ClientCoreBridge.allowsInsecureHttp("http://sub.localhost:4096"))
        assertEquals(true, ClientCoreBridge.allowsInsecureHttp("https://example.com"))
        assertEquals(false, ClientCoreBridge.allowsInsecureHttp("192.168.1.10"))
    }

    @Test
    fun parityNetworkRetryStatusAndBackoff() {
        requireNative()
        val mismatches = mutableListOf<String>()
        var checked = 0

        // 0. HTTP method idempotency parity (DELETE and TRACE must be Unsafe, matching Kotlin & Rust)
        val expectedIdempotency = mapOf(
            "GET" to RequestIdempotency.Idempotent,
            "HEAD" to RequestIdempotency.Idempotent,
            "PUT" to RequestIdempotency.Idempotent,
            "OPTIONS" to RequestIdempotency.Idempotent,
            "POST" to RequestIdempotency.Unsafe,
            "PATCH" to RequestIdempotency.Unsafe,
            "DELETE" to RequestIdempotency.Unsafe,
            "TRACE" to RequestIdempotency.Unsafe,
        )
        for ((method, expected) in expectedIdempotency) {
            checked++
            val actual = RequestIdempotency.forMethod(method)
            if (actual != expected) {
                mismatches += "  - method=$method | expected=$expected | actual=$actual"
            }
        }
        // Verify DELETE/TRACE (Unsafe) do not retry on 502 or Interrupted in either Kotlin or Rust
        for (method in listOf("DELETE", "TRACE")) {
            val idem = RequestIdempotency.forMethod(method)
            assertEquals(RequestIdempotency.Unsafe, idem)
            val kt502 = OpenCodeClientError("err", statusCode = 502).retryVerdict(idem)
            val rs502 = ClientCoreBridge.evaluateRetry(
                CoreEvaluateRetryRequest(
                    policy = "request",
                    idempotency = "unsafe",
                    attempt = 1,
                    elapsedMs = 0L,
                    outcome = CoreRetryOutcome.HttpStatus(status = 502),
                ),
            )
            assertTrue("Kotlin should treat $method 502 as Permanent", kt502 is RetryVerdict.Permanent)
            assertTrue("Rust should GiveUp on $method 502", rs502 is CoreRetryDecision.GiveUp)

            val ktInterrupted = OpenCodeClientError.unreachable(TransportFailure.Interrupted).retryVerdict(idem)
            val rsInterrupted = ClientCoreBridge.evaluateRetry(
                CoreEvaluateRetryRequest(
                    policy = "request",
                    idempotency = "unsafe",
                    attempt = 1,
                    elapsedMs = 0L,
                    outcome = CoreRetryOutcome.Transport(failure = "interrupted"),
                ),
            )
            assertTrue("Kotlin should treat $method Interrupted as Permanent", ktInterrupted is RetryVerdict.Permanent)
            assertTrue("Rust should GiveUp on $method Interrupted", rsInterrupted is CoreRetryDecision.GiveUp)
        }

        // 1. HTTP status classification across idempotent vs unsafe
        val statuses = listOf(408, 429, 503, 502, 504, 520, 521, 522, 523, 524, 525, 526, 527, 528, 529, 530, 500, 401, 403, 404, 422)
        for (status in statuses) {
            for (idem in listOf(RequestIdempotency.Idempotent, RequestIdempotency.Unsafe)) {
                checked++
                val ktVerdict = OpenCodeClientError("err", statusCode = status).retryVerdict(idem)
                val ktRetryable = ktVerdict is RetryVerdict.Transient
                val rsDecision = ClientCoreBridge.evaluateRetry(
                    CoreEvaluateRetryRequest(
                        policy = "request",
                        idempotency = if (idem == RequestIdempotency.Idempotent) "idempotent" else "unsafe",
                        attempt = 1,
                        elapsedMs = 0L,
                        outcome = CoreRetryOutcome.HttpStatus(status = status),
                        jitterUnit = 0.5,
                    ),
                )
                val rsRetryable = rsDecision is CoreRetryDecision.Retry
                if (ktRetryable != rsRetryable) {
                    mismatches += "  - status=$status idem=$idem | Kotlin=$ktVerdict | Rust=$rsDecision"
                }
            }
        }

        // 2. Transport failure classification across idempotent vs unsafe
        val transports = listOf(
            TransportFailure.NotSent to "not_sent",
            TransportFailure.Interrupted to "interrupted",
            TransportFailure.TimedOut to "timed_out",
        )
        for ((ktFailure, rsFailure) in transports) {
            for (idem in listOf(RequestIdempotency.Idempotent, RequestIdempotency.Unsafe)) {
                checked++
                val ktVerdict = OpenCodeClientError.unreachable(ktFailure).retryVerdict(idem)
                val ktRetryable = ktVerdict is RetryVerdict.Transient
                val rsDecision = ClientCoreBridge.evaluateRetry(
                    CoreEvaluateRetryRequest(
                        policy = "request",
                        idempotency = if (idem == RequestIdempotency.Idempotent) "idempotent" else "unsafe",
                        attempt = 1,
                        elapsedMs = 0L,
                        outcome = CoreRetryOutcome.Transport(failure = rsFailure),
                        jitterUnit = 0.5,
                    ),
                )
                val rsRetryable = rsDecision is CoreRetryDecision.Retry
                if (ktRetryable != rsRetryable) {
                    mismatches += "  - transport=$ktFailure idem=$idem | Kotlin=$ktVerdict | Rust=$rsDecision"
                }
            }
        }

        // 3. Backoff delays, Retry-After, retryWindow overflow, maxAttempts, inclusive 15s fastWindow, slow_attempt, offline
        data class BackoffCase(
            val label: String,
            val ktPolicy: RetryPolicy,
            val rsPolicy: String,
            val priorElapsedMs: List<Long>,
            val attempt: Int,
            val slowAttempt: Int? = null,
            val elapsedMs: Long,
            val offline: Boolean = false,
            val retryAfterMs: Long? = null,
            val jitterUnit: Double = 0.5,
        )

        val backoffCases = listOf(
            BackoffCase("request_attempt1_u0", RetryPolicy.request, "request", emptyList(), 1, null, 0L, false, null, 0.0),
            BackoffCase("request_attempt1_u0.5", RetryPolicy.request, "request", emptyList(), 1, null, 0L, false, null, 0.5),
            BackoffCase("request_attempt1_u1.0", RetryPolicy.request, "request", emptyList(), 1, null, 0L, false, null, 1.0),
            BackoffCase("request_attempt3_u0.5", RetryPolicy.request, "request", listOf(0L, 1_000L), 3, null, 2_000L, false, null, 0.5),
            BackoffCase("request_attempt5_max_reached", RetryPolicy.request, "request", listOf(0L, 1_000L, 2_000L, 5_000L), 5, null, 10_000L, false, null, 0.5),
            BackoffCase("request_retry_after_5s", RetryPolicy.request, "request", emptyList(), 1, null, 0L, false, 5_000L, 0.5),
            BackoffCase("request_retry_after_30s_exact", RetryPolicy.request, "request", emptyList(), 1, null, 0L, false, 30_000L, 0.5),
            BackoffCase("request_retry_after_31s_exceeds", RetryPolicy.request, "request", emptyList(), 1, null, 0L, false, 31_000L, 0.5),
            BackoffCase("request_window_exhausted_30s", RetryPolicy.request, "request", emptyList(), 1, null, 30_000L, false, null, 0.5),
            BackoffCase("request_delay_exceeds_remaining_window", RetryPolicy.request, "request", emptyList(), 1, null, 29_500L, false, null, 0.5),
            BackoffCase("request_retry_after_exceeds_remaining_window", RetryPolicy.request, "request", emptyList(), 1, null, 25_000L, false, 10_000L, 0.5),
            BackoffCase("once_attempt1", RetryPolicy.once, "once", emptyList(), 1, null, 0L, false, null, 0.5),
            BackoffCase("stream_fast_window_at_15s_exact", RetryPolicy.stream, "stream", listOf(1_000L, 3_000L, 7_000L), 4, null, 15_000L, false, null, 1.0),
            BackoffCase("stream_after_fast_window_slow_attempt_1", RetryPolicy.stream, "stream", listOf(1_000L, 3_000L, 7_000L, 15_000L), 5, 1, 16_000L, false, null, 1.0),
            BackoffCase("stream_after_fast_window_slow_attempt_2", RetryPolicy.stream, "stream", listOf(1_000L, 3_000L, 7_000L, 15_000L, 16_000L), 6, 2, 20_000L, false, null, 1.0),
            BackoffCase("request_offline_waits_for_network", RetryPolicy.request, "request", emptyList(), 1, null, 5_000L, true, null, 1.0),
            BackoffCase("stream_offline_waits_for_network", RetryPolicy.stream, "stream", emptyList(), 1, null, 0L, true, null, 1.0),
            BackoffCase("request_offline_window_exhausted", RetryPolicy.request, "request", emptyList(), 1, null, 30_000L, true, null, 1.0),
            BackoffCase("stream_overflow_offline_does_not_wait", RetryPolicy.streamOverflow, "stream_overflow", emptyList(), 1, null, 0L, true, null, 1.0),
        )

        for (c in backoffCases) {
            checked++
            val ktBackoff = RetryBackoff(c.ktPolicy)
            for (prevElapsed in c.priorElapsedMs) {
                ktBackoff.decide(RetryVerdict.Transient(null), prevElapsed.milliseconds, offline = false, unit = 0.5)
            }
            val ktDecision = ktBackoff.decide(
                RetryVerdict.Transient(c.retryAfterMs?.milliseconds),
                c.elapsedMs.milliseconds,
                offline = c.offline,
                unit = c.jitterUnit,
            )
            val rsDecision = ClientCoreBridge.evaluateRetry(
                CoreEvaluateRetryRequest(
                    policy = c.rsPolicy,
                    idempotency = "idempotent",
                    attempt = c.attempt,
                    slowAttempt = c.slowAttempt,
                    elapsedMs = c.elapsedMs,
                    offline = c.offline,
                    outcome = CoreRetryOutcome.HttpStatus(status = 503, retryAfterMs = c.retryAfterMs),
                    jitterUnit = c.jitterUnit,
                ),
            )
            val ktSummary = when (ktDecision) {
                is RetryBackoff.Decision.Retry -> "Retry(delayMs=${ktDecision.after.inWholeMilliseconds})"
                is RetryBackoff.Decision.WaitForNetwork -> "WaitForNetwork(${ktDecision.upTo})"
                RetryBackoff.Decision.GiveUp -> "GiveUp"
            }
            val rsSummary = when (rsDecision) {
                is CoreRetryDecision.Retry -> "Retry(delayMs=${rsDecision.delayMs}, waitForNetwork=${rsDecision.waitForNetwork})"
                is CoreRetryDecision.GiveUp -> "GiveUp(${rsDecision.reason})"
                null -> "null"
            }
            val equal = when {
                ktDecision is RetryBackoff.Decision.GiveUp && rsDecision is CoreRetryDecision.GiveUp -> true
                ktDecision is RetryBackoff.Decision.WaitForNetwork && rsDecision is CoreRetryDecision.Retry ->
                    rsDecision.delayMs == 0L && rsDecision.waitForNetwork
                ktDecision is RetryBackoff.Decision.Retry && rsDecision is CoreRetryDecision.Retry ->
                    ktDecision.after.inWholeMilliseconds == rsDecision.delayMs &&
                        (!c.offline || !rsDecision.waitForNetwork)
                else -> false
            }
            if (!equal) {
                mismatches += "  - ${c.label} | Kotlin=$ktSummary | Rust=$rsSummary"
            }
        }

        assertNoMismatches("NetworkRetry vs evaluateRetry", checked, mismatches)
    }

    @Test
    fun parityModelSearchRanking() {
        requireNative()
        val ktModels = listOf(
            OpenCodeModel(modelID = "claude-sonnet-4-5", providerID = "anthropic", name = "Claude Sonnet 4.5", canonicalProviderID = "anthropic"),
            OpenCodeModel(modelID = "claude-opus-4-1", providerID = "anthropic", name = "Claude Opus 4.1", canonicalProviderID = "anthropic"),
            OpenCodeModel(modelID = "gpt-4o", providerID = "openai", name = "GPT 4o", canonicalProviderID = "openai"),
            OpenCodeModel(modelID = "gpt-4.1", providerID = "openai", name = "GPT-4.1", canonicalProviderID = "openai"),
            OpenCodeModel(modelID = "gpt-5", providerID = "openai", name = "GPT-5", canonicalProviderID = "openai"),
            OpenCodeModel(modelID = "gemini-2-5-pro", providerID = "google", name = "Gemini 2.5 Pro", canonicalProviderID = "google"),
            OpenCodeModel(modelID = "claude-sonnet-4-5-alt", providerID = "openrouter", name = "claude-sonnet-4-5", canonicalProviderID = "anthropic"),
        )
        val rsModels = ktModels.map { m ->
            CoreModelInfo(
                id = m.modelID,
                catalogId = m.catalogID ?: m.key,
                name = m.name,
                providerId = m.providerID,
                providerTitle = ModelProviderGroup.title(m.providerID),
                canonicalProvider = m.canonicalProviderID,
            )
        }

        // Exact Kotlin == Rust ranking parity across version hyphen-to-dot, multi-token, fuzzy, compact, diacritic, and ties
        val parityQueries = listOf(
            "claude",
            "sonnet",
            "4.5",
            "2.5",
            "claude 4.5",
            "4.5 claude",
            "snt",       // 3-char fuzzy subsequence
            "gpt4",      // compact space-stripped match
            "gpt5",      // compact space/hyphen-stripped match
            "5",         // version part after dot & standalone 5
            "anthropic",
            "opus",
            "café",      // diacritic folding (no match)
            "",          // empty query preserves original order
        )

        val mismatches = mutableListOf<String>()
        for (q in parityQueries) {
            val ktRankedIds = ModelSearch.rank(ktModels, q).map { it.id }
            val rsRanked = ClientCoreBridge.rankModels(CoreRankModelsRequest(query = q, models = rsModels, limit = 50))
            val rsRankedIds = rsRanked?.map { ktModels[it.index].id }
            if (ktRankedIds != rsRankedIds) {
                mismatches += "  - query='$q' | Kotlin=$ktRankedIds | Rust=$rsRankedIds (raw=$rsRanked)"
            }
        }
        assertNoMismatches("ModelSearch.rank vs rankModels", parityQueries.size, mismatches)

        // Compact dot-stripped query "gpt41" matches "GPT-4.1" cleanly in Rust
        val gpt41Ranked = ClientCoreBridge.rankModels(CoreRankModelsRequest(query = "gpt41", models = rsModels, limit = 50))
        assertNotNull(gpt41Ranked)
        assertEquals(listOf("openai/gpt-4.1"), gpt41Ranked!!.map { ktModels[it.index].id })

        // Mid-number digit match prohibition: "5" must NOT match "GPT-45" or "20250514" in either Kotlin or Rust
        val digitBoundaryKt = listOf(
            OpenCodeModel(modelID = "gpt-45", providerID = "openai", name = "GPT-45", canonicalProviderID = "openai"),
            OpenCodeModel(modelID = "claude-20250514", providerID = "anthropic", name = "Claude 20250514", canonicalProviderID = "anthropic"),
            OpenCodeModel(modelID = "claude-sonnet-4-5", providerID = "anthropic", name = "Claude Sonnet 4.5", canonicalProviderID = "anthropic"),
        )
        val digitBoundaryRs = digitBoundaryKt.map { m ->
            CoreModelInfo(
                id = m.modelID,
                catalogId = m.catalogID ?: m.key,
                name = m.name,
                providerId = m.providerID,
                providerTitle = ModelProviderGroup.title(m.providerID),
                canonicalProvider = m.canonicalProviderID,
            )
        }
        assertEquals(
            listOf("anthropic/claude-sonnet-4-5"),
            ModelSearch.rank(digitBoundaryKt, "5").map { it.id },
        )
        assertEquals(
            listOf("anthropic/claude-sonnet-4-5"),
            ClientCoreBridge.rankModels(CoreRankModelsRequest(query = "5", models = digitBoundaryRs, limit = 50))!!
                .map { digitBoundaryKt[it.index].id },
        )

        // Tie preservation: equal-scoring models keep original catalog order (no length bias)
        val tieKt = listOf(
            OpenCodeModel(modelID = "alpha-long-suffix", providerID = "provider-a", name = "Alpha Long Suffix"),
            OpenCodeModel(modelID = "alpha-b", providerID = "provider-b", name = "Alpha B"),
        )
        val tieRs = tieKt.map { m ->
            CoreModelInfo(id = m.modelID, catalogId = m.key, name = m.name, providerId = m.providerID)
        }
        val ktTieOrder = ModelSearch.rank(tieKt, "alpha").map { it.id }
        val rsTieOrder = ClientCoreBridge.rankModels(CoreRankModelsRequest(query = "alpha", models = tieRs, limit = 50))!!
            .map { tieKt[it.index].id }
        assertEquals(listOf("provider-a/alpha-long-suffix", "provider-b/alpha-b"), ktTieOrder)
        assertEquals(ktTieOrder, rsTieOrder)
    }

    @Test
    fun parityEventBatcherCoalescing() = runTest {
        requireNative()
        val mismatches = mutableListOf<String>()
        var checked = 0

        // Case 1: Adjacent TextDelta coalescing for same session/message/part
        run {
            checked++
            val ktOut = mutableListOf<OpenCodeServerEvent>()
            val ktBatcher = EventBatcher(
                scope = backgroundScope,
                clock = TestClock(),
                emit = { ev -> ktOut += ev; EventEmission.Enqueued(EventBatcher.BUFFER_CAPACITY) },
            )
            ktBatcher.receive(OpenCodeServerEvent.ContentBatch("s1", listOf(TextStarted("m1", 0), TextDelta("m1", 0, "Hel"))))
            ktBatcher.receive(OpenCodeServerEvent.ContentBatch("s1", listOf(TextDelta("m1", 0, "lo"), TextDelta("m1", 0, "!"))))
            ktBatcher.flush()
            val ktDeltas = ktOut.filterIsInstance<OpenCodeServerEvent.ContentBatch>()
                .flatMap { it.events }
                .filterIsInstance<TextDelta>()
                .map { it.delta }

            val rsDeltas = RustEventBatcher(75L, 256, 128).use { b ->
                assertEquals(0, b.push("""{"type":"text_started","session_id":"s1","message_id":"m1","part_id":"m1-text-0"}""", 0L))
                assertEquals(0, b.push("""{"type":"text_delta","session_id":"s1","message_id":"m1","part_id":"m1-text-0","delta":"Hel"}""", 10L))
                assertEquals(0, b.push("""{"type":"text_delta","session_id":"s1","message_id":"m1","part_id":"m1-text-0","delta":"lo"}""", 20L))
                assertEquals(0, b.push("""{"type":"text_delta","session_id":"s1","message_id":"m1","part_id":"m1-text-0","delta":"!"}""", 30L))
                assertFalse(b.shouldFlush(30L))
                assertTrue(b.shouldFlush(75L))
                val drained = json.parseToJsonElement(b.drain(75L)).jsonArray
                drained.filter { it.jsonObject["type"]?.jsonPrimitive?.content == "text_delta" }
                    .map { it.jsonObject["delta"]!!.jsonPrimitive.content }
            }
            if (ktDeltas != rsDeltas) {
                mismatches += "  - adjacent_text_deltas | Kotlin=$ktDeltas | Rust=$rsDeltas"
            }
        }

        // Case 2: Adjacent ReasoningDelta and ToolInputDelta coalescing
        run {
            checked++
            val ktOut = mutableListOf<OpenCodeLiveContentEvent>()
            val ktBatcher = EventBatcher(
                scope = backgroundScope,
                clock = TestClock(),
                emit = { ev -> ktOut += (ev as OpenCodeServerEvent.ContentBatch).events; EventEmission.Enqueued(EventBatcher.BUFFER_CAPACITY) },
            )
            ktBatcher.receive(
                OpenCodeServerEvent.ContentBatch(
                    "s1",
                    listOf(
                        ReasoningStarted("m1", 0),
                        ReasoningDelta("m1", 0, "think "),
                        ReasoningDelta("m1", 0, "more"),
                        ToolInputDelta("m1", "t1", "{\"a\":"),
                        ToolInputDelta("m1", "t1", "1}"),
                    ),
                ),
            )
            ktBatcher.flush()
            val ktSummary = ktOut.map {
                when (it) {
                    is ReasoningStarted -> "rs"
                    is ReasoningDelta -> "rd:${it.delta}"
                    is ToolInputDelta -> "td:${it.delta}"
                    else -> it.toString()
                }
            }

            val rsSummary = RustEventBatcher(75L, 256, 128).use { b ->
                b.push("""{"type":"reasoning_started","session_id":"s1","message_id":"m1","part_id":"m1-reasoning-0"}""", 0L)
                b.push("""{"type":"reasoning_delta","session_id":"s1","message_id":"m1","part_id":"m1-reasoning-0","delta":"think "}""", 1L)
                b.push("""{"type":"reasoning_delta","session_id":"s1","message_id":"m1","part_id":"m1-reasoning-0","delta":"more"}""", 2L)
                b.push("""{"type":"tool_input_delta","session_id":"s1","message_id":"m1","part_id":"m1-tool-t1","tool_id":"t1","delta":"{\"a\":"}""", 3L)
                b.push("""{"type":"tool_input_delta","session_id":"s1","message_id":"m1","part_id":"m1-tool-t1","tool_id":"t1","delta":"1}"}""", 4L)
                json.parseToJsonElement(b.drain(75L)).jsonArray.map { el ->
                    val obj = el.jsonObject
                    when (val t = obj["type"]!!.jsonPrimitive.content) {
                        "reasoning_started" -> "rs"
                        "reasoning_delta" -> "rd:${obj["delta"]!!.jsonPrimitive.content}"
                        "tool_input_delta" -> "td:${obj["delta"]!!.jsonPrimitive.content}"
                        else -> t
                    }
                }
            }
            if (ktSummary != rsSummary) {
                mismatches += "  - reasoning_and_tool_deltas | Kotlin=$ktSummary | Rust=$rsSummary"
            }
        }

        // Case 3: Interleaved sessions (s1 delta, s2 delta, s1 delta)
        run {
            checked++
            val ktOut = mutableListOf<Pair<String, String>>()
            val ktBatcher = EventBatcher(
                scope = backgroundScope,
                clock = TestClock(),
                emit = { ev ->
                    val cb = ev as OpenCodeServerEvent.ContentBatch
                    cb.events.filterIsInstance<TextDelta>().forEach { ktOut += cb.sessionID to it.delta }
                    EventEmission.Enqueued(EventBatcher.BUFFER_CAPACITY)
                },
            )
            ktBatcher.receive(OpenCodeServerEvent.ContentBatch("s1", listOf(TextDelta("m1", 0, "A"))))
            ktBatcher.receive(OpenCodeServerEvent.ContentBatch("s2", listOf(TextDelta("m2", 0, "X"))))
            ktBatcher.receive(OpenCodeServerEvent.ContentBatch("s1", listOf(TextDelta("m1", 0, "B"))))
            ktBatcher.flush()

            val rsOut = RustEventBatcher(75L, 256, 128).use { b ->
                b.push("""{"type":"text_delta","session_id":"s1","message_id":"m1","part_id":"m1-text-0","delta":"A"}""", 0L)
                b.push("""{"type":"text_delta","session_id":"s2","message_id":"m2","part_id":"m2-text-0","delta":"X"}""", 1L)
                b.push("""{"type":"text_delta","session_id":"s1","message_id":"m1","part_id":"m1-text-0","delta":"B"}""", 2L)
                json.parseToJsonElement(b.drain(75L)).jsonArray.map { el ->
                    val obj = el.jsonObject
                    obj["session_id"]!!.jsonPrimitive.content to obj["delta"]!!.jsonPrimitive.content
                }
            }
            if (ktOut != rsOut) {
                mismatches += "  - interleaved_sessions_coalescing | Kotlin=$ktOut | Rust=$rsOut"
            }
        }

        // Case 4: Accumulated text prefix on TextDelta after TextStarted
        run {
            checked++
            val ktOut = mutableListOf<OpenCodeLiveContentEvent>()
            val ktBatcher = EventBatcher(
                scope = backgroundScope,
                clock = TestClock(),
                emit = { ev -> ktOut += (ev as OpenCodeServerEvent.ContentBatch).events; EventEmission.Enqueued(EventBatcher.BUFFER_CAPACITY) },
            )
            ktBatcher.receive(OpenCodeServerEvent.ContentBatch("s1", listOf(TextStarted("m1", 0), TextDelta("m1", 0, "First"))))
            ktBatcher.flush()
            ktBatcher.receive(OpenCodeServerEvent.ContentBatch("s1", listOf(TextDelta("m1", 0, " second"))))
            ktBatcher.flush()
            val ktSecondAccumulated = (ktOut.last() as TextDelta).accumulatedText

            val rsSecondAccumulated = RustEventBatcher(75L, 256, 128).use { b ->
                b.push("""{"type":"text_started","session_id":"s1","message_id":"m1","part_id":"m1-text-0"}""", 0L)
                b.push("""{"type":"text_delta","session_id":"s1","message_id":"m1","part_id":"m1-text-0","delta":"First"}""", 1L)
                b.drain(75L)
                b.push("""{"type":"text_delta","session_id":"s1","message_id":"m1","part_id":"m1-text-0","delta":" second"}""", 80L)
                val secondBatch = json.parseToJsonElement(b.drain(160L)).jsonArray
                secondBatch.last().jsonObject["accumulated_text"]?.jsonPrimitive?.content
            }
            if (ktSecondAccumulated != rsSecondAccumulated) {
                mismatches += "  - accumulated_text_in_drained_delta | Kotlin=$ktSecondAccumulated | Rust=$rsSecondAccumulated"
            }
        }

        // Case 5: Non-content event triggers immediate flush barrier in both Kotlin and Rust
        run {
            checked++
            val ktEvents = mutableListOf<String>()
            val ktBatcher = EventBatcher(
                scope = backgroundScope,
                clock = TestClock(),
                emit = { ev ->
                    ktEvents += when (ev) {
                        is OpenCodeServerEvent.ContentBatch -> "batch:${ev.events.size}"
                        is OpenCodeServerEvent.ExecutionEnded -> "ended"
                        else -> ev.toString()
                    }
                    EventEmission.Enqueued(EventBatcher.BUFFER_CAPACITY)
                },
            )
            ktBatcher.receive(OpenCodeServerEvent.ContentBatch("s1", listOf(TextDelta("m1", 0, "hi"))))
            ktBatcher.receive(OpenCodeServerEvent.ExecutionEnded("s1"))
            val ktFlushedImmediately = ktEvents == listOf("batch:1", "ended")

            val rsFlushNowOnStatus = RustEventBatcher(75L, 256, 128).use { b ->
                b.push("""{"type":"text_delta","session_id":"s1","message_id":"m1","part_id":"m1-text-0","delta":"hi"}""", 0L)
                val outcome = b.push("""{"type":"session_status","session_id":"s1","status":"idle","busy":false}""", 10L)
                outcome == 1 // BatchPushOutcome::FlushNow
            }
            if (ktFlushedImmediately != rsFlushNowOnStatus) {
                mismatches += "  - non_content_event_flush_barrier | Kotlin(flushedImmediately)=$ktFlushedImmediately | Rust(pushReturnedFlushNow)=$rsFlushNowOnStatus"
            }
        }

        assertNoMismatches("EventBatcher vs OpenCodeCore.EventBatcher", checked, mismatches)
    }

    @Test
    fun parityDiffPreviewAndContentJniSmoke() {
        requireNative()
        val mismatches = mutableListOf<String>()
        var checked = 0

        // 1. Compare Android DiffPreviewLines.lines algorithm (from :feature:media) vs Rust diffPreviewLines
        val patch = """
            diff --git a/src/Foo.kt b/src/Foo.kt
            index 1111111..2222222 100644
            --- a/src/Foo.kt
            +++ b/src/Foo.kt
            @@ -1,3 +1,3 @@
             fun greet() {
            -    println("old")
            +    println("new")
             }
        """.trimIndent()

        // Verbatim copy of Android's DiffPreviewLines.lines(patch, 60) from feature/media/.../DiffPreview.kt:59-74
        fun androidDiffPreviewLines(p: String, limit: Int = 60): List<Pair<String, String>> {
            val result = mutableListOf<Pair<String, String>>()
            for (line in p.split("\n")) {
                if (line.startsWith("Index:") || line.startsWith("===") || line.startsWith("---") || line.startsWith("+++") || line.startsWith("\\")) continue
                val kind = when {
                    line.startsWith("@@") -> "Hunk"
                    line.startsWith("+") -> "Added"
                    line.startsWith("-") -> "Removed"
                    else -> "Context"
                }
                if (kind == "Context" && line.isEmpty() && result.isEmpty()) continue
                result += kind to line
                if (result.size == limit) break
            }
            while (result.lastOrNull()?.let { it.first == "Context" && it.second.isEmpty() } == true) result.removeAt(result.lastIndex)
            return result
        }

        checked++
        val ktDiffLines = androidDiffPreviewLines(patch, 60)
        val rsDiffLines = ClientCoreBridge.diffPreviewLines(patch, 60)?.map { it.kind to it.text }
        if (ktDiffLines != rsDiffLines) {
            mismatches += "  - diffPreviewLines_git_patch | Kotlin(DiffPreviewLines.lines)=$ktDiffLines | Rust(diffPreviewLines)=$rsDiffLines"
        }
        // Explicitly verify git headers emitted as Context and sigils preserved
        assertEquals("Context" to "diff --git a/src/Foo.kt b/src/Foo.kt", rsDiffLines?.get(0))
        assertEquals("Context" to "index 1111111..2222222 100644", rsDiffLines?.get(1))
        assertEquals("Hunk" to "@@ -1,3 +1,3 @@", rsDiffLines?.get(2))
        assertEquals("Context" to " fun greet() {", rsDiffLines?.get(3))
        assertEquals("Removed" to "-    println(\"old\")", rsDiffLines?.get(4))
        assertEquals("Added" to "+    println(\"new\")", rsDiffLines?.get(5))

        // Also test parseUnifiedDiff directly through JNI
        val parsedFiles = ClientCoreBridge.parseUnifiedDiff(patch)
        assertNotNull("parseUnifiedDiff returned null", parsedFiles)
        assertEquals(1, parsedFiles!!.size)
        assertEquals("src/Foo.kt", parsedFiles[0].oldPath)
        assertEquals("src/Foo.kt", parsedFiles[0].newPath)
        assertEquals(1, parsedFiles[0].additions)
        assertEquals(1, parsedFiles[0].deletions)
        assertEquals(1, parsedFiles[0].hunks.size)

        // Test parseMarkdown, healMarkdownTail, highlightCode directly through JNI
        val mdBlocks = ClientCoreBridge.parseMarkdown("# Title\n\nHello **world**\n\n```kotlin\nval x = 1\n```")
        assertNotNull("parseMarkdown returned null", mdBlocks)
        assertEquals(3, mdBlocks!!.size)

        val healed = ClientCoreBridge.healMarkdownTail("Hello **unclosed")
        assertEquals("Hello **unclosed**", healed)

        val highlighted = ClientCoreBridge.highlightCode("val x = 42 // comment\nval s = \"hi\"", "kotlin")
        assertNotNull("highlightCode returned null", highlighted)
        assertTrue("Expected kotlin tokens", highlighted!!.tokens.any { it.kind == "Keyword" })
        assertTrue("Expected number token", highlighted.tokens.any { it.kind == "Number" })
        assertTrue("Expected comment token", highlighted.tokens.any { it.kind == "Comment" })
        assertTrue("Expected string token", highlighted.tokens.any { it.kind == "String" })

        assertNoMismatches("DiffPreviewLines & Content JNI", checked, mismatches)
    }
}
