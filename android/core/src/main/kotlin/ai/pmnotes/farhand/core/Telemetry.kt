package ai.pmnotes.farhand.core

import org.json.JSONArray
import org.json.JSONObject

/**
 * Client telemetry (docs/telemetry.md; allowlist protocol/telemetry/events.json). Only counts, durations and
 * enum values: never what's on the screen, typed, copied, names of files or free text.
 */
data class TelemetryEvent(val name: String, val ts: Long, val s: Map<String, String> = emptyMap(), val n: Map<String, Double> = emptyMap()) {
    fun toJson(): JSONObject = JSONObject().put("name", name).put("ts", ts).apply {
        if (s.isNotEmpty()) put("s", JSONObject(s))
        if (n.isNotEmpty()) put("n", JSONObject().apply { n.forEach { (k, v) -> put(k, if (v == Math.floor(v) && Math.abs(v) < 1e15) v.toLong() else v) } })
    }

    companion object {
        fun fromJson(o: JSONObject): TelemetryEvent? = try {
            val s = o.optJSONObject("s")?.let { j -> j.keys().asSequence().associateWith { j.getString(it) } } ?: emptyMap()
            val n = o.optJSONObject("n")?.let { j -> j.keys().asSequence().associateWith { j.getDouble(it) } } ?: emptyMap()
            TelemetryEvent(o.getString("name"), o.getLong("ts"), s, n)
        } catch (_: Exception) { null }
    }
}

/** What the batch's `app` object says: the marketing version (x.y.z); the server knows a Debug build from its sign-in. */
data class TelemetryApp(val version: String, val build: Int, val os: String, val installAgeDays: Int) {
    fun toJson(): JSONObject = JSONObject().put("platform", "android")
        .put("version", if (version.matches(Regex("^[0-9]+\\.[0-9]+\\.[0-9]+$"))) version else "0.0.0").apply {
        if (build > 0) put("build", build)
        if (os.matches(Regex("^[0-9]+(\\.[0-9]+){0,2}$"))) put("os", os)
        put("install_age_days", installAgeDays.coerceIn(0, 100000))
    }
}

/** Typed constructors for the events Android sends. */
object TelemetryEvents {
    val FEATURES = setOf("input_trackpad", "input_touch", "input_pan", "keyboard_opened", "zoom_used", "terminal_opened",
        "always_relay_on", "clipboard_sync", "display_switched", "files_sent", "files_received", "resolution_changed",
        "privacy_screen", "zoom_detail", "zoom_detail_fallback")
    val ERRORS = setOf("ice_failed", "signaling_timeout", "signaling_closed", "auth_failed", "pairing_failed", "decode_failed",
        "terminal_failed", "other", "host_busy")

    fun appLaunch(first: Boolean, now: Long = Clock.nowMs()) = TelemetryEvent("app_launch", now, n = mapOf("first_launch" to if (first) 1.0 else 0.0))
    fun feature(name: String, now: Long = Clock.nowMs()): TelemetryEvent? =
        if (name in FEATURES) TelemetryEvent("feature", now, mapOf("name" to name), mapOf("count" to 1.0)) else null
    fun error(code: String, now: Long = Clock.nowMs()) = TelemetryEvent("error", now, mapOf("code" to if (code in ERRORS) code else "other"))
    fun optOut(now: Long = Clock.nowMs()) = TelemetryEvent("telemetry_opt_out", now)
}

/** Percentiles of what a session saw, collected each stats tick (client side). */
class SessionQualityCollector(private val kind: String, private val network: String) {
    private val rtts = ArrayList<Double>()
    private val fps = ArrayList<Double>()
    private val decode = ArrayList<Double>()
    private val jitter = ArrayList<Double>()
    var firstFrameMs: Long? = null
    var codec = "unknown"
    var localType = "unknown"
    var remoteType = "unknown"
    var route = "unknown"
    var width = 0; var height = 0
    var bytesIn = 0L; var bytesOut = 0L
    var lost = 0L; var received = 0L
    var freezes = 0L; var freezeS = 0.0; var pli = 0L
    var resolutionChanges = 0; var viewChanges = 0
    val unusedPct = ArrayList<Double>()
    private var started = Clock.nowMs()

    fun sample(rttMs: Double?, framesPerSecond: Double?, decodeMs: Double?, jitterMs: Double?) {
        rttMs?.let { if (it >= 0 && rtts.size < 20_000) rtts.add(it) }
        framesPerSecond?.let { if (it >= 0 && fps.size < 20_000) fps.add(it) }
        decodeMs?.let { if (it >= 0 && decode.size < 20_000) decode.add(it) }
        jitterMs?.let { if (it >= 0 && jitter.size < 20_000) jitter.add(it) }
    }

    private fun pct(v: List<Double>, q: Double): Double? {
        if (v.isEmpty()) return null
        val s = v.sorted()
        return s[((s.size - 1) * q).toInt()]
    }

    private val path get() = if (localType == "relay" || remoteType == "relay") "relayed" else if (localType == "unknown") "unknown" else "direct"

    fun quality(endReason: String, localHour: Int, now: Long = Clock.nowMs()): TelemetryEvent {
        val n = HashMap<String, Double>()
        firstFrameMs?.let { n["first_frame_ms"] = it.coerceIn(0, 600_000).toDouble() }
        pct(rtts, 0.5)?.let { n["rtt_p50_ms"] = it.coerceIn(0.0, 60_000.0) }
        pct(rtts, 0.95)?.let { n["rtt_p95_ms"] = it.coerceIn(0.0, 60_000.0) }
        pct(fps, 0.5)?.let { n["fps_p50"] = it.coerceIn(0.0, 240.0) }
        pct(decode, 0.5)?.let { n["decode_ms_p50"] = it.coerceIn(0.0, 10_000.0) }
        if (width > 0) { n["width"] = width.coerceAtMost(16384).toDouble(); n["height"] = height.coerceAtMost(16384).toDouble() }
        n["bytes_in"] = bytesIn.toDouble(); n["bytes_out"] = bytesOut.toDouble()
        if (path == "relayed") n["relayed_bytes"] = (bytesIn + bytesOut).toDouble()
        n["duration_s"] = ((now - started) / 1000).coerceIn(0, 604_800).toDouble()
        n["local_hour"] = localHour.coerceIn(0, 23).toDouble()
        val s = mapOf("role" to "client", "peer_platform" to "mac", "kind" to kind, "path" to path,
            "local_type" to localType, "remote_type" to remoteType, "network" to network, "codec" to codec,
            "end_reason" to endReason, "route" to route)
        return TelemetryEvent("session_quality", now, s, n)
    }

    /** Screen sessions only: how the picture fitted this screen and how smooth it was. */
    fun video(resolution: String, viewW: Int, viewH: Int, viewScale: Double, displayW: Int, displayH: Int, now: Long = Clock.nowMs()): TelemetryEvent {
        val n = HashMap<String, Double>()
        n["view_w_pt"] = viewW.coerceIn(0, 10_000).toDouble(); n["view_h_pt"] = viewH.coerceIn(0, 10_000).toDouble()
        n["view_scale"] = viewScale.coerceIn(0.0, 4.0)
        n["display_w"] = displayW.coerceIn(0, 16384).toDouble(); n["display_h"] = displayH.coerceIn(0, 16384).toDouble()
        pct(unusedPct, 0.5)?.let { n["unused_view_pct"] = it.coerceIn(0.0, 100.0) }
        pct(fps, 0.05)?.let { n["fps_p5"] = it.coerceIn(0.0, 240.0) }
        if (received + lost > 0) n["loss_pct"] = (100.0 * lost / (received + lost)).coerceIn(0.0, 100.0)
        n["freezes"] = freezes.coerceIn(0, 1_000_000).toDouble(); n["freeze_s"] = freezeS.coerceIn(0.0, 604_800.0)
        n["pli"] = pli.coerceIn(0, 1_000_000).toDouble()
        pct(jitter, 0.5)?.let { n["jitter_ms_p50"] = it.coerceIn(0.0, 10_000.0) }
        n["resolution_changes"] = resolutionChanges.coerceIn(0, 10_000).toDouble()
        n["view_changes"] = viewChanges.coerceIn(0, 10_000).toDouble()
        return TelemetryEvent("session_video", now, mapOf("role" to "client", "resolution" to resolution), n)
    }
}

/**
 * Queues events on disk and sends them in batches (at most 50, at most once a minute, plus when the app goes to
 * the background). Events older than 7 days are dropped. With "Share usage data" off nothing is queued, except
 * the opt-out itself.
 */
class TelemetryClient(
    private val store: StringStore,
    private val app: () -> TelemetryApp,
    private val enabled: () -> Boolean,
    private val send: suspend (JSONObject) -> Unit,
) {
    companion object {
        const val KEY = "telemetry.queue"
        const val MAX_QUEUE = 500
        const val MAX_BATCH = 50
        const val MAX_AGE_MS = 7L * 86_400_000
        const val MIN_INTERVAL_MS = 60_000L
    }
    private val lock = Any()
    private var lastSend = 0L

    fun record(e: TelemetryEvent?) {
        if (e == null || (!enabled() && e.name != "telemetry_opt_out")) return
        synchronized(lock) {
            val q = load()
            q.add(e)
            while (q.size > MAX_QUEUE) q.removeAt(0)
            save(q)
        }
    }

    fun pending(): List<TelemetryEvent> = synchronized(lock) { load() }

    /** Sends what's queued; [force] ignores the once-a-minute limit (going to the background). */
    suspend fun flush(force: Boolean = false, now: Long = Clock.nowMs()) {
        val batch = synchronized(lock) {
            if (!force && now - lastSend < MIN_INTERVAL_MS) return
            val q = load().filter { now - it.ts < MAX_AGE_MS }.toMutableList()
            save(q)
            if (q.isEmpty()) return
            lastSend = now
            q.take(MAX_BATCH)
        }
        val body = JSONObject().put("app", app().toJson()).put("events", JSONArray().apply { batch.forEach { put(it.toJson()) } })
        try {
            send(body)
        } catch (e: ApiException) {
            // 4xx other than rate limiting: the batch itself is bad; drop it rather than retry forever.
            if (e.status == 429 || e.status >= 500) return
        } catch (_: Exception) { return }
        synchronized(lock) {
            val q = load()
            q.removeAll(batch.toSet())
            save(q)
        }
    }

    private fun load(): MutableList<TelemetryEvent> {
        val raw = store.get(KEY) ?: return mutableListOf()
        return try {
            val a = JSONArray(raw)
            (0 until a.length()).mapNotNull { TelemetryEvent.fromJson(a.getJSONObject(it)) }.toMutableList()
        } catch (_: Exception) { mutableListOf() }
    }

    private fun save(q: List<TelemetryEvent>) { store.put(KEY, JSONArray().apply { q.forEach { put(it.toJson()) } }.toString()) }
}
