package ai.pmnotes.farhand.android.data

import ai.pmnotes.farhand.core.FloatingPlacement
import ai.pmnotes.farhand.core.PairingInvite
import android.content.Context
import android.os.Build
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue

/** How a tap on a Mac card behaves, and the other on-device choices (the Apple apps' `client.*` keys). */
class Settings(context: Context) {
    private val p = context.applicationContext.getSharedPreferences("farhand_settings", Context.MODE_PRIVATE)

    var deviceName by mutableStateOf(p.getString("deviceName", "") ?: "")
        private set
    var shareClipboard by mutableStateOf(p.getBoolean("shareClipboard", true))
        private set
    var alwaysRelay by mutableStateOf(p.getBoolean("alwaysRelay", false))
        private set
    var requireBiometric by mutableStateOf(p.getBoolean("requireBiometric", false))
        private set
    var showPreviews by mutableStateOf(p.getBoolean("showPreviews", true))
        private set
    var directTouch by mutableStateOf(p.getBoolean("directTouch", false))
        private set
    var ctrlAsCommand by mutableStateOf(p.getBoolean("ctrlAsCommand", true))
        private set
    var keepScreenOn by mutableStateOf(p.getBoolean("keepScreenOn", true))
        private set
    /** "Use HEVC video": off by default, as on the iPhone (the Mac answers H.265 only when the offer lists it). */
    var useHevc by mutableStateOf(p.getBoolean("useHevc", false))
        private set
    /** "Share usage data" (docs/telemetry.md): on by default, with the notice on the empty home screen. */
    var usageData by mutableStateOf(p.getBoolean("usageData", true))
        private set

    /** What Macs and the server see. Android gives apps the model name ("Pixel 9"), but an owner-chosen name wins. */
    fun effectiveDeviceName(): String =
        PairingInvite.sanitizedName(deviceName.ifBlank { Build.MODEL ?: "Android" }, fallback = "Android")

    /** The name the owner set, never the system default (sent as `SessionOptions.client_name`). */
    fun chosenDeviceName(): String = deviceName.trim()

    /** Where the session toolbar floats (`session.toolbarPlacement` on the iPhone). */
    var toolbarPlacement by mutableStateOf(FloatingPlacement.of(p.getFloat("toolbarX", 0.5f), p.getFloat("toolbarY", 1f)))
        private set
    fun updateToolbarPlacement(v: FloatingPlacement) {
        toolbarPlacement = v; p.edit().putFloat("toolbarX", v.x).putFloat("toolbarY", v.y).apply()
    }

    fun updateDeviceName(v: String) { deviceName = v.take(40); p.edit().putString("deviceName", deviceName).apply() }
    fun updateShareClipboard(v: Boolean) { shareClipboard = v; p.edit().putBoolean("shareClipboard", v).apply() }
    fun updateAlwaysRelay(v: Boolean) { alwaysRelay = v; p.edit().putBoolean("alwaysRelay", v).apply() }
    fun updateRequireBiometric(v: Boolean) { requireBiometric = v; p.edit().putBoolean("requireBiometric", v).apply() }
    fun updateShowPreviews(v: Boolean) { showPreviews = v; p.edit().putBoolean("showPreviews", v).apply() }
    fun updateDirectTouch(v: Boolean) { directTouch = v; p.edit().putBoolean("directTouch", v).apply() }
    fun updateCtrlAsCommand(v: Boolean) { ctrlAsCommand = v; p.edit().putBoolean("ctrlAsCommand", v).apply() }
    fun updateKeepScreenOn(v: Boolean) { keepScreenOn = v; p.edit().putBoolean("keepScreenOn", v).apply() }
    fun updateUseHevc(v: Boolean) { useHevc = v; p.edit().putBoolean("useHevc", v).apply() }
    fun updateUsageData(v: Boolean) { usageData = v; p.edit().putBoolean("usageData", v).apply() }

    // Per-Mac choices (Edit… on the iPhone): kept on this device only.
    fun macName(hostId: String): String? = p.getString("mac.$hostId.name", null)
    fun setMacName(hostId: String, name: String) { p.edit().putString("mac.$hostId.name", name).apply() }
    fun macQuality(hostId: String): Int = p.getInt("mac.$hostId.quality", 0)
    fun setMacQuality(hostId: String, preset: Int) { p.edit().putInt("mac.$hostId.quality", preset).apply() }
    fun macPrivacy(hostId: String): Int = p.getInt("mac.$hostId.privacy", 0)
    fun setMacPrivacy(hostId: String, mode: Int) { p.edit().putInt("mac.$hostId.privacy", mode).apply() }
    fun macAfterSession(hostId: String): Int = p.getInt("mac.$hostId.after", 0)
    fun setMacAfterSession(hostId: String, v: Int) { p.edit().putInt("mac.$hostId.after", v).apply() }
    fun lastUsed(hostId: String): Long = p.getLong("lastUsed.$hostId", 0)
    fun touchLastUsed(hostId: String) { p.edit().putLong("lastUsed.$hostId", System.currentTimeMillis()).apply() }

    fun forgetMac(hostId: String) {
        val e = p.edit()
        p.all.keys.filter { it.startsWith("mac.$hostId.") || it == "lastUsed.$hostId" }.forEach { e.remove(it) }
        e.apply()
    }
}
