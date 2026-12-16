package ai.pmnotes.farhand.core

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class ReportedVersionTest {
    @Test fun releaseOnAPhoneReportsItsVersion() = assertEquals("0.1.20", ReportedVersion.of("0.1.20", debug = false, emulator = false))
    @Test fun releaseOnAnEmulatorIsNotAUser() = assertEquals("emu", ReportedVersion.of("0.1.20", debug = false, emulator = true))
    @Test fun debugIsDev() = assertEquals("dev", ReportedVersion.of("0.1.20", debug = true, emulator = true))

    @Test fun recognisesTheEmulator() {
        // What the emulator used for the 0.1.20 tests reported (name sdk_gphone64_arm64).
        assertTrue(ReportedVersion.looksLikeEmulator(
            "google/sdk_gphone64_arm64/emu64a:15/AE3A.240806.005/12228598:user/release-keys", "ranchu", "sdk_gphone64_arm64", "sdk_gphone64_arm64"))
        assertFalse(ReportedVersion.looksLikeEmulator(
            "google/husky/husky:15/AP4A.250105.002/12701944:user/release-keys", "husky", "husky", "Pixel 8 Pro"))
    }
}
