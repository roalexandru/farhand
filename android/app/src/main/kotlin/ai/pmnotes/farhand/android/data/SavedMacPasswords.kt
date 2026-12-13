package ai.pmnotes.farhand.android.data

import android.content.Context
import android.os.Build
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * Mac passwords the user chose to keep for the Unlock button (like `SavedMacPasswords` on iOS): one per Mac,
 * on this device only (no backup), sealed with a Keystore key that works only for a few seconds after the
 * user unlocks with their fingerprint, face or screen lock. Forget removes it. Never logged.
 */
class SavedMacPasswords(context: Context) {
    private val prefs = context.applicationContext.getSharedPreferences("farhand_macpw", Context.MODE_PRIVATE)
    private val alias = "farhand.macpw.v1"

    fun has(hostId: String) = prefs.contains(hostId)

    private fun key(): SecretKey {
        val ks = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (ks.getKey(alias, null) as? SecretKey)?.let { return it }
        val b = KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256)
            .setUserAuthenticationRequired(true)
            .setInvalidatedByBiometricEnrollment(true)
        if (Build.VERSION.SDK_INT >= 30) {
            b.setUserAuthenticationParameters(15, KeyProperties.AUTH_BIOMETRIC_STRONG or KeyProperties.AUTH_DEVICE_CREDENTIAL)
        } else {
            @Suppress("DEPRECATION") b.setUserAuthenticationValidityDurationSeconds(15)
        }
        return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore").apply { init(b.build()) }.generateKey()
    }

    /** Call within a few seconds of a successful BiometricPrompt. */
    fun save(hostId: String, password: String): Boolean = try {
        val c = Cipher.getInstance("AES/GCM/NoPadding").apply { init(Cipher.ENCRYPT_MODE, key()) }
        val sealed = c.iv + c.doFinal(password.toByteArray(Charsets.UTF_8))
        prefs.edit().putString(hostId, Base64.encodeToString(sealed, Base64.NO_WRAP)).commit()
    } catch (_: Exception) { false }

    /** Call within a few seconds of a successful BiometricPrompt. Null if missing or the key was invalidated. */
    fun read(hostId: String): String? = try {
        val bytes = Base64.decode(prefs.getString(hostId, null) ?: return null, Base64.NO_WRAP)
        val c = Cipher.getInstance("AES/GCM/NoPadding").apply { init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, bytes, 0, 12)) }
        String(c.doFinal(bytes, 12, bytes.size - 12), Charsets.UTF_8)
    } catch (e: android.security.keystore.KeyPermanentlyInvalidatedException) {
        forget(hostId); null
    } catch (_: Exception) { null }

    fun forget(hostId: String) { prefs.edit().remove(hostId).apply() }
}
