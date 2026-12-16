package ai.pmnotes.farhand.android

import ai.pmnotes.farhand.android.data.KeystoreStore
import ai.pmnotes.farhand.android.data.Settings
import ai.pmnotes.farhand.android.data.SnapshotStore
import ai.pmnotes.farhand.core.ApiBasePolicy
import ai.pmnotes.farhand.core.ApiClient
import ai.pmnotes.farhand.core.DeviceIdentity
import ai.pmnotes.farhand.core.StringStore
import ai.pmnotes.farhand.core.TelemetryApp
import ai.pmnotes.farhand.core.TelemetryClient
import ai.pmnotes.farhand.core.TelemetryEvent
import ai.pmnotes.farhand.core.TelemetryEvents
import ai.pmnotes.farhand.core.TrustStore
import android.app.Application
import androidx.compose.runtime.getValue
import androidx.compose.runtime.setValue
import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.Build
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch

/** App-wide objects: this device's identity, who it trusts, the server client and telemetry. */
class FarhandApp : Application() {
    lateinit var secure: KeystoreStore
    lateinit var identity: DeviceIdentity
    lateinit var trust: TrustStore
    lateinit var settings: Settings
    lateinit var snapshots: SnapshotStore
    lateinit var telemetry: TelemetryClient
    lateinit var updater: ai.pmnotes.farhand.android.data.Updater
    private val apis = HashMap<String, ApiClient>()
    val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    /** Changes when a Mac's preview was saved, so the home screen shows it without a restart. */
    var snapshotsVersion by androidx.compose.runtime.mutableIntStateOf(0)
    /** Screen sessions and terminals open now; an update never installs while one is (data/Updater.kt). */
    @Volatile var openSessions = 0

    override fun onCreate() {
        super.onCreate()
        secure = KeystoreStore(this)
        identity = DeviceIdentity.loadOrCreate(secure)
        trust = TrustStore(secure)
        settings = Settings(this)
        snapshots = SnapshotStore(this)
        updater = ai.pmnotes.farhand.android.data.Updater(this)
        val prefs = getSharedPreferences("farhand_telemetry", MODE_PRIVATE)
        val plain = object : StringStore {
            override fun get(key: String): String? = prefs.getString(key, null)
            override fun put(key: String, value: String) { prefs.edit().putString(key, value).apply() }
        }
        val first = !prefs.contains("installedAt")
        if (first) prefs.edit().putLong("installedAt", System.currentTimeMillis()).apply()
        val installedAt = prefs.getLong("installedAt", System.currentTimeMillis())
        telemetry = TelemetryClient(
            plain,
            app = {
                // The marketing version, as the Apple apps send it: a Debug build registered as "dev" at sign-in (an emulator
                // as "emu", AppVersion.reported), which is what files its telemetry under the dev channel.
                TelemetryApp(BuildConfig.VERSION_NAME, BuildConfig.VERSION_CODE,
                    Build.VERSION.RELEASE ?: "", ((System.currentTimeMillis() - installedAt) / 86_400_000).toInt())
            },
            enabled = { settings.usageData },
            send = { body -> telemetryApi().telemetryBatch(body) },
        )
        telemetry.record(TelemetryEvents.appLaunch(first))
    }

    /** The server for a Mac: the official one unless a Debug build was paired against a local dev server. */
    @Synchronized
    fun api(apiBase: String = ""): ApiClient {
        val base = ApiBasePolicy.allowed(apiBase, debug = BuildConfig.DEBUG).ifEmpty { ApiBasePolicy.OFFICIAL }
        return apis.getOrPut(base) {
            ApiClient(base, identity, { settings.effectiveDeviceName() }, AppVersion.reported)
        }
    }

    /** Telemetry goes to the server of the Mac used last (the official one, except a Debug build on a dev server). */
    private fun telemetryApi(): ApiClient = api(trust.all().maxByOrNull { settings.lastUsed(it.deviceId) }?.apiBase ?: "")

    fun record(e: TelemetryEvent?) = telemetry.record(e)
    fun feature(name: String) = telemetry.record(TelemetryEvents.feature(name))

    /** Sends what's queued; [force] when the app goes to the background. */
    fun flushTelemetry(force: Boolean) { scope.launch { runCatching { telemetry.flush(force) } } }

    /** "Share usage data": the server is told either way, and the opt-out itself is the last event sent. */
    fun setUsageData(on: Boolean) {
        if (!on) telemetry.record(TelemetryEvents.optOut())
        settings.updateUsageData(on)
        scope.launch {
            runCatching { telemetryApi().telemetryPreference(on) }
            runCatching { telemetry.flush(force = true) }
        }
    }

    /** wifi / cellular / wired / other / unknown, for session telemetry. */
    fun networkType(): String {
        val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
        val caps = cm.getNetworkCapabilities(cm.activeNetwork) ?: return "unknown"
        return when {
            caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) -> "wifi"
            caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> "cellular"
            caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) -> "wired"
            else -> "other"
        }
    }
}

val Context.farhand: FarhandApp get() = applicationContext as FarhandApp
