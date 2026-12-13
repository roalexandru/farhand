package ai.pmnotes.farhand.core

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

class SelfUpdateTest {
    private val sha = "a".repeat(64)
    private fun list(apk: String = "Farhand-0.1.20-130.apk", build: Int = 130, sha256: String = sha, bytes: Long = 1000, version: String = "0.1.20") =
        """{"latest":{"version":"$version","build":$build,"apk":"$apk","sha256":"$sha256","bytes":$bytes,"min_sdk":26,"date":"2026-12-13"}}"""

    @Test fun parsesAndOffers() {
        val r = assertNotNull(AndroidRelease.parse(list()))
        assertEquals("0.1.20", r.version); assertEquals(130, r.build)
        assertTrue(r.isUpdateFor(129, 34))
        assertFalse(r.isUpdateFor(130, 34))
        assertFalse(r.isUpdateFor(1, 25))
    }

    @Test fun refusesAnythingOff() {
        for (bad in listOf(
            list(apk = "../x.apk"), list(apk = "https://evil.example/x.apk"), list(apk = "latest.apk"), list(apk = "x.dmg"),
            list(build = 0), list(sha256 = "xyz"), list(bytes = 0), list(bytes = AndroidRelease.MAX_BYTES + 1), list(version = "dev"),
            "not json", "{}",
        )) assertNull(AndroidRelease.parse(bad), bad)
    }
}
