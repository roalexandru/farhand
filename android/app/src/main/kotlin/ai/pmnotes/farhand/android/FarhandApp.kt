package ai.pmnotes.farhand.android

import ai.pmnotes.farhand.android.data.KeystoreStore
import ai.pmnotes.farhand.android.data.Settings
import ai.pmnotes.farhand.core.ApiBasePolicy
import ai.pmnotes.farhand.core.ApiClient
import ai.pmnotes.farhand.core.DeviceIdentity
import ai.pmnotes.farhand.core.TrustStore
import android.app.Application
import android.content.Context

/** App-wide objects: this device's identity, who it trusts, and the server client. */
class FarhandApp : Application() {
    lateinit var secure: KeystoreStore
    lateinit var identity: DeviceIdentity
    lateinit var trust: TrustStore
    lateinit var settings: Settings
    private val apis = HashMap<String, ApiClient>()

    override fun onCreate() {
        super.onCreate()
        secure = KeystoreStore(this)
        identity = DeviceIdentity.loadOrCreate(secure)
        trust = TrustStore(secure)
        settings = Settings(this)
    }

    /** The server for a Mac: the official one unless a Debug build was paired against a local dev server. */
    @Synchronized
    fun api(apiBase: String = ""): ApiClient {
        val base = ApiBasePolicy.allowed(apiBase, debug = BuildConfig.DEBUG).ifEmpty { ApiBasePolicy.OFFICIAL }
        return apis.getOrPut(base) {
            ApiClient(base, identity, { settings.effectiveDeviceName() }, if (BuildConfig.DEBUG) "dev" else BuildConfig.VERSION_NAME)
        }
    }
}

val Context.farhand: FarhandApp get() = applicationContext as FarhandApp
