package ai.pmnotes.farhand.core

import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue
import kotlin.test.Test

class TrustStoreTest {
    private fun host(): TrustedHost {
        val ed = Rand.bytes(32)
        return TrustedHost(DeviceId.from(ed), ed, Rand.bytes(32), "Mac")
    }

    /** A store whose stored value exists but can't be opened (a lost Keystore key). */
    private class Broken : StringStore {
        val writes = ArrayList<String>()
        override fun get(key: String): String? = throw IllegalStateException("can't open")
        override fun put(key: String, value: String) { writes += value }
    }

    @Test fun unreadableListIsNeverOverwritten() {
        val store = Broken()
        val t = TrustStore(store)
        assertTrue(t.all().isEmpty())
        assertFalse(t.add(host()))
        assertTrue(store.writes.isEmpty())
    }

    @Test fun damagedListIsNeverOverwritten() {
        val mem = MemoryStringStore().also { it.put("trusted_hosts.v1", "{not json") }
        val t = TrustStore(mem)
        assertFalse(t.add(host()))
        assertEquals("{not json", mem.get("trusted_hosts.v1"))
    }

    @Test fun normalAddAndRead() {
        val t = TrustStore(MemoryStringStore())
        val h = host()
        assertTrue(t.add(h))
        assertEquals(h.deviceId, t.all().single().deviceId)
    }
}
