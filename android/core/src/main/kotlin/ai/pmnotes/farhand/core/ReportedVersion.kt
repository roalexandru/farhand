package ai.pmnotes.farhand.core

/**
 * The version this device reports to the server when it signs in or pairs, as the Apple apps do
 * (AppVersion.swift): "dev" for a Debug build and "emu" for a build running on an emulator, so
 * neither counts as a user's device. A published APK installed on an emulator (end-to-end tests,
 * screenshots) would otherwise count, because its version alone looks like a release.
 */
object ReportedVersion {
    fun of(versionName: String, debug: Boolean, emulator: Boolean): String = when {
        debug -> "dev"
        emulator -> "emu"
        else -> versionName
    }

    /** The Android emulator's build properties (android.os.Build). */
    fun looksLikeEmulator(fingerprint: String, hardware: String, product: String, model: String): Boolean =
        fingerprint.startsWith("generic") || fingerprint.contains("emulator") ||
            hardware == "goldfish" || hardware == "ranchu" ||
            product.startsWith("sdk_") || product.contains("emulator") || product.contains("simulator") ||
            model.startsWith("sdk_g") || model.contains("Android SDK built for")
}
