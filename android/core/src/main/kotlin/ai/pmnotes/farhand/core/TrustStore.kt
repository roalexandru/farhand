package ai.pmnotes.farhand.core

import org.json.JSONArray
import org.json.JSONObject

/** A paired Mac: the keys the user confirmed when pairing. Handshake messages are verified only against these. */
data class TrustedHost(
    val deviceId: String,
    val ed25519: ByteArray,
    val x25519: ByteArray,
    val name: String,
    val apiBase: String = "",
    val pairedAtMs: Long = Clock.nowMs(),
) {
    override fun equals(other: Any?) = other is TrustedHost && deviceId == other.deviceId && ed25519.contentEquals(other.ed25519)
    override fun hashCode() = deviceId.hashCode()
}

/** Small string store the app backs with encrypted preferences. */
interface StringStore {
    fun get(key: String): String?
    fun put(key: String, value: String)
}

class MemoryStringStore : StringStore {
    private val m = HashMap<String, String>()
    override fun get(key: String) = m[key]
    override fun put(key: String, value: String) { m[key] = value }
}

class TrustStore(private val store: StringStore) {
    private val key = "trusted_hosts.v1"
    private val lock = Any()
    private var cache: List<TrustedHost>? = null
    /** The stored list exists but couldn't be read: nothing is written over it, so it can still be recovered. */
    private var unreadable = false

    fun all(): List<TrustedHost> = synchronized(lock) { load() }

    fun host(id: String): TrustedHost? = all().firstOrNull { it.deviceId == id }

    /** Returns false if the entry could not be saved: never report success for a Mac that won't be trusted. */
    fun add(host: TrustedHost): Boolean = synchronized(lock) {
        val list = load().filterNot { it.deviceId == host.deviceId } + host
        save(list)
    }

    fun rename(id: String, name: String) = synchronized(lock) {
        save(load().map { if (it.deviceId == id) it.copy(name = PairingInvite.sanitizedName(name)) else it })
    }

    fun remove(id: String) = synchronized(lock) { save(load().filterNot { it.deviceId == id }) }

    private fun load(): List<TrustedHost> {
        cache?.let { return it }
        val raw = try { store.get(key) } catch (_: Exception) { unreadable = true; return emptyList() }
        if (raw == null) return emptyList<TrustedHost>().also { cache = it }
        val list = try {
            val arr = JSONArray(raw)
            (0 until arr.length()).mapNotNull {
                val o = arr.getJSONObject(it)
                val ed = o.getString("ed").fromBase64Url() ?: return@mapNotNull null
                val x = o.getString("x").fromBase64Url() ?: return@mapNotNull null
                if (ed.size != 32 || x.size != 32 || DeviceId.from(ed) != o.getString("id")) return@mapNotNull null
                TrustedHost(o.getString("id"), ed, x, o.optString("name", "Mac"), o.optString("api"), o.optLong("at"))
            }
        } catch (_: Exception) { unreadable = true; return emptyList() }
        cache = list
        unreadable = false
        return list
    }

    private fun save(list: List<TrustedHost>): Boolean {
        if (unreadable) return false
        val arr = JSONArray()
        list.forEach {
            arr.put(JSONObject().put("id", it.deviceId).put("ed", it.ed25519.toBase64Url()).put("x", it.x25519.toBase64Url())
                .put("name", it.name).put("api", it.apiBase).put("at", it.pairedAtMs))
        }
        return try { store.put(key, arr.toString()); cache = list; true } catch (_: Exception) { false }
    }
}
