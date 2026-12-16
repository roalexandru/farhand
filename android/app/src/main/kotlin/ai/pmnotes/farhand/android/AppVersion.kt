package ai.pmnotes.farhand.android

import ai.pmnotes.farhand.core.ReportedVersion
import android.os.Build

/** The version sent to the server at sign-in and pairing ("dev" for Debug, "emu" on an emulator). */
object AppVersion {
    val reported: String by lazy {
        ReportedVersion.of(BuildConfig.VERSION_NAME, BuildConfig.DEBUG,
            ReportedVersion.looksLikeEmulator(Build.FINGERPRINT ?: "", Build.HARDWARE ?: "", Build.PRODUCT ?: "", Build.MODEL ?: ""))
    }
}
