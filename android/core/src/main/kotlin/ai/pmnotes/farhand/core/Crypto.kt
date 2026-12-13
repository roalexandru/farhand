package ai.pmnotes.farhand.core

import org.bouncycastle.crypto.agreement.X25519Agreement
import org.bouncycastle.crypto.params.Ed25519PrivateKeyParameters
import org.bouncycastle.crypto.params.Ed25519PublicKeyParameters
import org.bouncycastle.crypto.params.X25519PrivateKeyParameters
import org.bouncycastle.crypto.params.X25519PublicKeyParameters
import org.bouncycastle.crypto.signers.Ed25519Signer
import java.security.MessageDigest
import javax.crypto.Mac
import javax.crypto.spec.SecretKeySpec

/** Signature and MAC domains (protocol README §1). */
object Domain {
    const val PEER = "farhand/v1/peer"
    const val PAIR_REQUEST = "farhand/v1/pair-request"
    const val PAIR_CHALLENGE = "farhand/v1/pair-challenge"
    const val PAIR_RESULT = "farhand/v1/pair-result"
    const val PAIRING_SAS = "farhand/v1/pairing-sas"
    const val PAIRING_WINDOW = "farhand/v1/pairing-window"
    const val AUTH = "farhand/v1/auth"

    /** domain || 0x00 || payload */
    fun separated(domain: String, payload: ByteArray = ByteArray(0)): ByteArray =
        domain.toByteArray(Charsets.UTF_8) + byteArrayOf(0) + payload
}

fun sha256(data: ByteArray): ByteArray = MessageDigest.getInstance("SHA-256").digest(data)

fun hmacSha256(key: ByteArray, data: ByteArray): ByteArray {
    val mac = Mac.getInstance("HmacSHA256")
    mac.init(SecretKeySpec(if (key.isEmpty()) ByteArray(32) else key, "HmacSHA256"))
    return mac.doFinal(data)
}

/** HKDF-SHA256 (RFC 5869). */
fun hkdfSha256(ikm: ByteArray, salt: ByteArray, info: ByteArray, length: Int): ByteArray {
    val prk = hmacSha256(if (salt.isEmpty()) ByteArray(32) else salt, ikm)
    var t = ByteArray(0)
    val out = java.io.ByteArrayOutputStream()
    var counter = 1
    while (out.size() < length) {
        t = hmacSha256(prk, t + info + byteArrayOf(counter.toByte()))
        out.write(t)
        counter++
    }
    return out.toByteArray().copyOf(length)
}

object DeviceId {
    /** Lowercase hex of SHA-256(ed25519_public)[0..16]. */
    fun from(ed25519Public: ByteArray): String = sha256(ed25519Public).copyOf(16).toHex()

    fun isValid(s: String): Boolean = s.length == 32 && s.all { it in '0'..'9' || it in 'a'..'f' }
}

/** 32 lowercase hex digits, never empty: no message is "for any session". */
object SessionId {
    fun isValid(s: String): Boolean = DeviceId.isValid(s)
    fun random(): String = Rand.bytes(16).toHex()
}

object Ed25519 {
    fun publicFromSeed(seed: ByteArray): ByteArray = Ed25519PrivateKeyParameters(seed, 0).generatePublicKey().encoded

    fun sign(seed: ByteArray, message: ByteArray): ByteArray {
        val s = Ed25519Signer()
        s.init(true, Ed25519PrivateKeyParameters(seed, 0))
        s.update(message, 0, message.size)
        return s.generateSignature()
    }

    fun verify(publicKey: ByteArray, message: ByteArray, signature: ByteArray): Boolean {
        if (publicKey.size != 32 || signature.size != 64) return false
        return try {
            val s = Ed25519Signer()
            s.init(false, Ed25519PublicKeyParameters(publicKey, 0))
            s.update(message, 0, message.size)
            s.verifySignature(signature)
        } catch (_: Exception) {
            false
        }
    }
}

object X25519 {
    fun publicFromPrivate(priv: ByteArray): ByteArray = X25519PrivateKeyParameters(priv, 0).generatePublicKey().encoded

    fun agree(privateKey: ByteArray, peerPublic: ByteArray): ByteArray {
        val a = X25519Agreement()
        a.init(X25519PrivateKeyParameters(privateKey, 0))
        val out = ByteArray(a.agreementSize)
        a.calculateAgreement(X25519PublicKeyParameters(peerPublic, 0), out, 0)
        return out
    }
}
