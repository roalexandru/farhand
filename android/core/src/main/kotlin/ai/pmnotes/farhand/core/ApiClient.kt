package ai.pmnotes.farhand.core

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import org.json.JSONObject
import java.util.concurrent.TimeUnit

class ApiException(val status: Int, val code: String, override val message: String, val retryAfterSeconds: Long? = null) :
    Exception("$status $code: $message")

data class IceServer(val urls: List<String>, val username: String?, val credential: String?)
data class IceConfig(val servers: List<IceServer>, val forceRelay: Boolean)

data class RemoteHost(
    val deviceId: String,
    val name: String,
    val platform: String,
    val online: Boolean,
    val lastSeenMs: Long,
    val ed25519Public: ByteArray,
)

/** An invite's `u=` server is honoured only if it is the official server (protocol README §4). */
object ApiBasePolicy {
    const val OFFICIAL = "https://farhand.pmnotes.ai/api/v1"
    fun allowed(apiBase: String, debug: Boolean = false): String {
        if (apiBase.isEmpty() || apiBase.trimEnd('/') == OFFICIAL) return ""
        if (debug) {
            val u = try { java.net.URI(apiBase) } catch (_: Exception) { return "" }
            if (u.host in setOf("localhost", "127.0.0.1", "[::1]", "::1")) return apiBase.trimEnd('/')
        }
        return ""
    }
}

/** REST client for the Worker (protocol README §2). Signs a challenge to get a one-hour token. */
class ApiClient(
    baseUrl: String = ApiBasePolicy.OFFICIAL,
    private val identity: DeviceIdentity,
    private val deviceName: () -> String,
    private val appVersion: String,
    private val http: OkHttpClient = defaultHttp,
) {
    val baseUrl: String = baseUrl.trimEnd('/')
    private var token: String? = null
    private var tokenExpiryMs = 0L

    companion object {
        val defaultHttp: OkHttpClient = OkHttpClient.Builder()
            .callTimeout(15, TimeUnit.SECONDS)
            .pingInterval(0, TimeUnit.SECONDS)
            .build()
        private val JSON = "application/json".toMediaType()
        const val MAX_INLINE_RETRY_SECONDS = 5L
    }

    suspend fun validToken(): String {
        val t = token
        if (t != null && tokenExpiryMs - Clock.nowMs() > 60_000) return t
        return try {
            authenticate()
        } catch (e: ApiException) {
            // Challenges are single-use: fetch a fresh one once.
            if (e.status == 401 && e.code == "challenge_used") authenticate() else throw e
        }
    }

    private suspend fun authenticate(): String {
        val challenge = request("POST", "/auth/challenge", JSONObject(), auth = false).getString("challenge")
        val sig = identity.sign(Domain.separated(Domain.AUTH, challenge.toByteArray(Charsets.UTF_8)))
        val body = JSONObject()
            .put("challenge", challenge)
            .put("ed25519_public", identity.ed25519Public.toBase64Url())
            .put("x25519_public", identity.x25519Public.toBase64Url())
            .put("signature", sig.toBase64Url())
            .put("name", deviceName())
            .put("platform", PLATFORM)
            .put("app_version", appVersion)
        val r = request("POST", "/auth/token", body, auth = false)
        token = r.getString("token")
        tokenExpiryMs = r.getLong("expires_at_ms")
        return token!!
    }

    fun invalidateToken() { token = null }

    suspend fun hosts(): List<RemoteHost> {
        val arr = request("GET", "/hosts").getJSONArray("hosts")
        return (0 until arr.length()).map {
            val h = arr.getJSONObject(it)
            RemoteHost(
                h.getString("device_id"), h.optString("name"), h.optString("platform"), h.optBoolean("online"),
                h.optLong("last_seen_ms"), (h.optString("ed25519_public").fromBase64Url() ?: ByteArray(0)),
            )
        }
    }

    /** The client forgets a host: its pairing with that host is removed on the server. */
    suspend fun removeHost(hostId: String) { request("DELETE", "/pairings/$hostId?as=client") }

    suspend fun iceConfig(): IceConfig {
        val r = request("GET", "/ice")
        val arr = r.getJSONArray("ice_servers")
        val servers = (0 until arr.length()).map {
            val s = arr.getJSONObject(it)
            val urls = s.get("urls").let { u ->
                if (u is org.json.JSONArray) (0 until u.length()).map { i -> u.getString(i) } else listOf(u.toString())
            }
            IceServer(urls, s.optString("username").ifEmpty { null }, s.optString("credential").ifEmpty { null })
        }
        return IceConfig(servers, r.optBoolean("force_relay"))
    }

    /** `Request` for the room WebSocket; the guest's window token goes in `X-Farhand-Window`. */
    suspend fun roomRequest(hostId: String, windowToken: ByteArray? = null): Request {
        val t = validToken()
        val url = baseUrl.replaceFirst("https://", "wss://").replaceFirst("http://", "ws://") + "/rooms/$hostId/ws"
        val b = Request.Builder().url(url.replaceFirst("wss://", "https://").replaceFirst("ws://", "http://"))
            .header("Authorization", "Bearer $t")
        if (windowToken != null && windowToken.isNotEmpty()) b.header("X-Farhand-Window", windowToken.toHex())
        return b.build()
    }

    /** Telemetry (docs/telemetry.md): one batch `{app, events}`; answers `{accepted, rejected}`. */
    suspend fun telemetryBatch(body: JSONObject): JSONObject = request("POST", "/telemetry", body)

    /** Telemetry: this device's "Share usage data" switch. */
    suspend fun telemetryPreference(enabled: Boolean) { request("PUT", "/telemetry/preference", JSONObject().put("enabled", enabled)) }

    /** Deletes this device from the server (README §2 `DELETE /device`). */
    suspend fun deleteDevice() { request("DELETE", "/device") }

    private suspend fun request(method: String, path: String, body: JSONObject? = null, auth: Boolean = true, retried: Boolean = false): JSONObject {
        val bearer = if (auth) validToken() else null
        val (status, text, retryAfter) = withContext(Dispatchers.IO) {
            val rb = body?.toString()?.toRequestBody(JSON)
            val req = Request.Builder().url(baseUrl + path)
                .method(method, rb ?: if (method == "POST") ByteArray(0).toRequestBody(null) else null)
                .apply { if (bearer != null) header("Authorization", "Bearer $bearer") }
                .build()
            http.newCall(req).execute().use { Triple(it.code, it.body?.string().orEmpty(), it.header("Retry-After")?.toLongOrNull()) }
        }
        if (status == 429) {
            val wait = retryAfter ?: 1L
            if (!retried && wait <= MAX_INLINE_RETRY_SECONDS) {
                delay(wait * 1000)
                return request(method, path, body, auth, retried = true)
            }
            throw ApiException(status, "rate_limited", "Too many requests, try again shortly.", wait)
        }
        if (status == 401 && auth && !retried) {
            token = null
            return request(method, path, body, auth, retried = true)
        }
        val json = try { if (text.isBlank()) JSONObject() else JSONObject(text) } catch (_: Exception) { JSONObject() }
        if (status !in 200..299) {
            throw ApiException(status, json.optString("error", "http_$status"), json.optString("message"))
        }
        return json
    }
}

const val PLATFORM = "PLATFORM_ANDROID"
