package ai.pmnotes.farhand.android.data

import ai.pmnotes.farhand.core.SecretStore
import ai.pmnotes.farhand.core.StoredKeys
import ai.pmnotes.farhand.core.StringStore
import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

class UnreadableStoreException(val storedKey: String, cause: Throwable) :
    IllegalStateException("Stored value '$storedKey' exists but can't be opened", cause)

/**
 * Strings sealed with an AES-GCM key that lives in the Android Keystore (hardware-backed where the device has it,
 * never exportable). The ciphertext sits in app-private preferences. Keys and pairings stay on this device:
 * backup and device transfer are switched off in the manifest.
 */
class KeystoreStore(context: Context, name: String = "farhand_secure") : StringStore, SecretStore {
    private val prefs = context.applicationContext.getSharedPreferences(name, Context.MODE_PRIVATE)
    private val alias = "farhand.$name.v1"

    private fun key(): SecretKey {
        val ks = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (ks.getKey(alias, null) as? SecretKey)?.let { return it }
        val gen = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        gen.init(
            KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256)
                .build(),
        )
        return gen.generateKey()
    }

    /**
     * Null only when nothing is stored. A stored value that can't be opened (the Keystore key is gone or unusable,
     * the data is damaged) throws [UnreadableStoreException]: returning null here made callers believe there was no
     * identity or no pairings and write fresh ones over the old, which destroyed them for good.
     */
    override fun get(key: String): String? {
        val raw = prefs.getString(key, null) ?: return null
        try {
            val bytes = Base64.decode(raw, Base64.NO_WRAP)
            val c = Cipher.getInstance("AES/GCM/NoPadding")
            c.init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, bytes, 0, 12))
            return String(c.doFinal(bytes, 12, bytes.size - 12), Charsets.UTF_8)
        } catch (e: Exception) {
            throw UnreadableStoreException(key, e)
        }
    }

    override fun put(key: String, value: String) {
        val c = Cipher.getInstance("AES/GCM/NoPadding")
        c.init(Cipher.ENCRYPT_MODE, key())
        val sealed = c.iv + c.doFinal(value.toByteArray(Charsets.UTF_8))
        // commit(), not apply(): the caller reports success only for what was really written.
        check(prefs.edit().putString(key, Base64.encodeToString(sealed, Base64.NO_WRAP)).commit()) { "write failed" }
    }

    fun remove(key: String) { prefs.edit().remove(key).apply() }

    override fun load(): StoredKeys? {
        val ed = get("identity.ed25519")?.let { Base64.decode(it, Base64.NO_WRAP) } ?: return null
        val x = get("identity.x25519")?.let { Base64.decode(it, Base64.NO_WRAP) } ?: return null
        return if (ed.size == 32 && x.size == 32) StoredKeys(ed, x) else null
    }

    override fun save(keys: StoredKeys) {
        put("identity.ed25519", Base64.encodeToString(keys.ed25519Seed, Base64.NO_WRAP))
        put("identity.x25519", Base64.encodeToString(keys.x25519Private, Base64.NO_WRAP))
    }
}
