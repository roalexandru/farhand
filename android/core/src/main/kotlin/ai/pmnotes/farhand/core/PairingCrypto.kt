package ai.pmnotes.farhand.core

import com.google.protobuf.ByteString
import farhand.v1.Pairing

object PairingCrypto {
    fun mac(inviteSecret: ByteArray, body: ByteArray): ByteArray =
        hmacSha256(inviteSecret, Domain.separated(Domain.PAIR_REQUEST, body))

    fun makeRequest(body: Pairing.PairRequestBody, identity: DeviceIdentity, inviteSecret: ByteArray): Pairing.PairRequest {
        val bytes = body.toByteArray()
        return Pairing.PairRequest.newBuilder()
            .setBody(ByteString.copyFrom(bytes))
            .setMac(ByteString.copyFrom(mac(inviteSecret, bytes)))
            .setSignature(ByteString.copyFrom(identity.sign(Domain.separated(Domain.PAIR_REQUEST, bytes))))
            .build()
    }

    /** SHA-256 of the signed PairRequest body: what binds a challenge and a result to one request. */
    fun requestHash(requestBody: ByteArray): ByteArray = sha256(requestBody)

    enum class Ceremony { BOUND, UNBOUND, FOREIGN }

    /**
     * How a host-signed challenge or result relates to the ceremony this client started.
     * [hostNonce] is null for a challenge (whose own nonce is what it introduces).
     */
    fun ceremony(
        requestHash: ByteArray,
        hostNonce: ByteArray? = null,
        expectedRequestHash: ByteArray,
        expectedHostNonce: ByteArray? = null,
        hostBinds: Boolean,
    ): Ceremony {
        if (requestHash.isEmpty() && (hostNonce ?: ByteArray(0)).isEmpty()) {
            return if (hostBinds) Ceremony.FOREIGN else Ceremony.UNBOUND
        }
        if (!constantTimeEquals(requestHash, expectedRequestHash)) return Ceremony.FOREIGN
        if (hostNonce != null) {
            if (expectedHostNonce == null || !constantTimeEquals(hostNonce, expectedHostNonce)) return Ceremony.FOREIGN
        }
        return Ceremony.BOUND
    }

    fun verifyChallenge(c: Pairing.PairChallenge, hostEd25519: ByteArray): Pairing.PairChallengeBody {
        if (!Ed25519.verify(hostEd25519, Domain.separated(Domain.PAIR_CHALLENGE, c.body.toByteArray()), c.signature.toByteArray())) {
            throw PairingException("bad_signature")
        }
        val b = try { Pairing.PairChallengeBody.parseFrom(c.body) } catch (_: Exception) { throw PairingException("malformed") }
        if (b.hostNonce.size() != 16) throw PairingException("malformed")
        return b
    }

    fun verifyResult(r: Pairing.PairResult, hostEd25519: ByteArray): Pairing.PairResultBody {
        if (!Ed25519.verify(hostEd25519, Domain.separated(Domain.PAIR_RESULT, r.body.toByteArray()), r.signature.toByteArray())) {
            throw PairingException("bad_signature")
        }
        return try { Pairing.PairResultBody.parseFrom(r.body) } catch (_: Exception) { throw PairingException("malformed") }
    }

    /** 6-digit SAS (protocol README §4). [sharedSecret] is X25519(own private, peer public). */
    fun sas(
        sharedSecret: ByteArray,
        inviteSecret: ByteArray,
        hostEd25519: ByteArray,
        clientEd25519: ByteArray,
        hostNonce: ByteArray,
        clientNonce: ByteArray,
    ): String {
        val salt = sha256(inviteSecret)
        val info = Domain.separated(Domain.PAIRING_SAS) + hostEd25519 + clientEd25519 + hostNonce + clientNonce
        val okm = hkdfSha256(sharedSecret, salt, info, 4)
        var n = 0L
        for (b in okm) n = (n shl 8) or (b.toLong() and 0xFF)
        return (n % 1_000_000L).toString().padStart(6, '0')
    }
}
