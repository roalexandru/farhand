package ai.pmnotes.farhand.core

import kotlinx.coroutines.runBlocking
import org.json.JSONObject
import java.io.File
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

/** Every event Android sends must pass the Worker's allowlist (protocol/telemetry/events.json). */
class TelemetryTest {
    private val spec: JSONObject by lazy {
        var dir: File? = File("").absoluteFile
        while (dir != null && !File(dir, "protocol/telemetry/events.json").exists()) dir = dir.parentFile
        JSONObject(File(dir!!, "protocol/telemetry/events.json").readText())
    }

    private fun assertValid(e: TelemetryEvent) {
        val es = spec.getJSONObject("events").optJSONObject(e.name) ?: error("unknown event ${e.name}")
        for ((k, v) in e.s) {
            val allowed = es.getJSONObject("strings").optJSONArray(k) ?: error("${e.name}.$k not allowed")
            assertTrue((0 until allowed.length()).any { allowed.getString(it) == v }, "${e.name}.$k = $v")
        }
        for ((k, v) in e.n) {
            val r = es.getJSONObject("numbers").optJSONArray(k) ?: error("${e.name}.$k not allowed")
            assertTrue(v >= r.getDouble(0) && v <= r.getDouble(1), "${e.name}.$k = $v")
        }
    }

    @Test fun eventsMatchTheAllowlist() {
        val platforms = spec.getJSONObject("app_fields").getJSONObject("platform").getJSONArray("enum")
        assertTrue((0 until platforms.length()).any { platforms.getString(it) == "android" })
        assertValid(TelemetryEvents.appLaunch(true))
        TelemetryEvents.FEATURES.forEach { assertValid(TelemetryEvents.feature(it)!!) }
        TelemetryEvents.ERRORS.forEach { assertValid(TelemetryEvents.error(it)) }
        assertValid(TelemetryEvents.error("nonsense"))
        assertValid(TelemetryEvents.optOut())
        val q = SessionQualityCollector("screen", "wifi")
        q.firstFrameMs = 420; q.codec = "h264"; q.localType = "host"; q.remoteType = "srflx"; q.route = "lan"
        q.width = 2560; q.height = 1440; q.bytesIn = 1_000_000; q.received = 1000; q.lost = 3
        repeat(30) { q.sample(20.0 + it, 60.0, 3.0, 8.0) }
        q.unusedPct.add(6.0)
        assertValid(q.quality("user", 14))
        assertValid(q.video("native", 915, 412, 2.625, 2560, 1440))
        assertValid(SessionQualityCollector("terminal", "cellular").quality("network", 3))
    }

    @Test fun queueRespectsTheSwitchAndSendsBatches() = runBlocking {
        val store = MemoryStringStore()
        var on = true
        val sent = ArrayList<JSONObject>()
        val c = TelemetryClient(store, { TelemetryApp("0.1.0", 0, "15", 0) }, { on }, { sent.add(it) })
        c.record(TelemetryEvents.appLaunch(false))
        on = false
        c.record(TelemetryEvents.feature("zoom_used"))
        c.record(TelemetryEvents.optOut())
        assertEquals(2, c.pending().size)
        c.flush(force = true)
        assertEquals(1, sent.size)
        assertEquals("android", sent[0].getJSONObject("app").getString("platform"))
        assertEquals("0.1.0", sent[0].getJSONObject("app").getString("version"))
        assertEquals("0.0.0", TelemetryApp("dev", 0, "", 0).toJson().getString("version"))
        assertEquals(2, sent[0].getJSONArray("events").length())
        assertEquals(0, c.pending().size)
    }
}
