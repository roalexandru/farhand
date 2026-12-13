package ai.pmnotes.farhand.core

import farhand.v1.Pairing
import org.json.JSONObject
import java.io.File
import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertTrue

/** Checks the Android core against the language-neutral vectors in /protocol/test-vectors. */
class VectorsTest {
    private fun load(name: String): JSONObject {
        var dir: File? = File("").absoluteFile
        while (dir != null && !File(dir, "protocol/test-vectors/$name.json").exists()) dir = dir.parentFile
        return JSONObject(File(dir ?: error("no vectors"), "protocol/test-vectors/$name.json").readText())
    }

    private fun device(name: String): JSONObject {
        val arr = load("keys").getJSONArray("devices")
        for (i in 0 until arr.length()) if (arr.getJSONObject(i).getString("name") == name) return arr.getJSONObject(i)
        error(name)
    }

    private fun identity(name: String): DeviceIdentity {
        val d = device(name)
        return DeviceIdentity(StoredKeys(d.getString("ed25519_seed_hex").hexToBytes(), d.getString("x25519_private_hex").hexToBytes()))
    }

    @Test fun keysAndDeviceIds() {
        for (n in listOf("host", "client")) {
            val d = device(n)
            val id = identity(n)
            assertEquals(d.getString("ed25519_public_hex"), id.ed25519Public.toHex())
            assertEquals(d.getString("x25519_public_hex"), id.x25519Public.toHex())
            assertEquals(d.getString("device_id"), id.deviceId)
        }
    }

    @Test fun authSignature() {
        val v = load("auth")
        val sig = identity(v.getString("device")).sign(Domain.separated(Domain.AUTH, v.getString("challenge").toByteArray()))
        assertEquals(v.getString("signature_hex"), sig.toHex())
    }

    @Test fun inviteParsesAndRejectsBadLinks() {
        val v = load("pairing").getJSONObject("invite")
        val invite = PairingInvite.parse(v.getString("url"))
        assertEquals(v.getString("host_device_id"), invite.hostDeviceId)
        assertEquals(v.getString("invite_secret_hex"), invite.inviteSecret.toHex())
        assertEquals(v.getString("host_name"), invite.hostName)
        assertTrue(invite.bindsCeremony)
        val legacy = PairingInvite.parse(v.getString("legacy_url"))
        assertEquals(invite.copy(bindsCeremony = false), legacy)
        assertEquals(invite, PairingInvite.parse(v.getString("case_insensitive_url")))
        val bad = v.getJSONArray("invalid")
        for (i in 0 until bad.length()) {
            val c = bad.getJSONObject(i)
            assertFailsWith<PairingException>(c.getString("name")) { PairingInvite.parse(c.getString("url")) }
        }
    }

    @Test fun pairingRequestMacSignatureAndSas() {
        val v = load("pairing")
        val inv = PairingInvite.parse(v.getJSONObject("invite").getString("url"))
        val req = v.getJSONObject("pair_request")
        val body = Pairing.PairRequestBody.parseFrom(req.getString("body_hex").hexToBytes())
        assertEquals(req.getString("mac_hex"), PairingCrypto.mac(inv.inviteSecret, req.getString("body_hex").hexToBytes()).toHex())
        val client = identity("client")
        val built = PairingCrypto.makeRequest(body, client, inv.inviteSecret)
        assertEquals(req.getString("body_hex"), built.body.toByteArray().toHex())
        assertTrue(Ed25519.verify(client.ed25519Public, Domain.separated(Domain.PAIR_REQUEST, built.body.toByteArray()), built.signature.toByteArray()))

        val ch = Pairing.PairChallenge.parseFrom(v.getJSONObject("pair_challenge").getString("wire_hex").hexToBytes())
        val chBody = PairingCrypto.verifyChallenge(ch, inv.hostEd25519)
        assertContentEquals(PairingCrypto.requestHash(built.body.toByteArray()), chBody.requestHash.toByteArray())

        val res = Pairing.PairResult.parseFrom(v.getJSONObject("pair_result").getString("wire_hex").hexToBytes())
        val resBody = PairingCrypto.verifyResult(res, inv.hostEd25519)
        assertTrue(resBody.approved)
        assertEquals(PairingCrypto.Ceremony.BOUND, PairingCrypto.ceremony(
            resBody.requestHash.toByteArray(), resBody.hostNonce.toByteArray(),
            PairingCrypto.requestHash(built.body.toByteArray()), chBody.hostNonce.toByteArray(), hostBinds = true))

        val sas = PairingCrypto.sas(client.sharedSecret(inv.hostX25519), inv.inviteSecret, inv.hostEd25519,
            client.ed25519Public, chBody.hostNonce.toByteArray(), body.clientNonce.toByteArray())
        assertEquals("475344", sas)
    }

    @Test fun peerMessageVectors() {
        val v = load("peer-messages")
        val cases = v.getJSONArray("cases")
        for (i in 0 until cases.length()) {
            val c = cases.getJSONObject(i)
            val trusted = c.getJSONObject("trusted_keys")
            val keys = trusted.keys().asSequence().associateWith { trusted.getString(it).hexToBytes() }
            val verifier = PeerMessageVerifier(c.getString("receiver_device_id"))
            val r = verifier.verify(c.getString("signed_peer_message_hex").hexToBytes(), c.getLong("verify_at_ms")) { keys[it] }
            val expected = c.getJSONObject("expected")
            if (expected.getBoolean("valid")) {
                assertTrue(r is PeerResult.Ok, c.getString("name"))
            } else {
                assertEquals(expected.getString("error"), (r as? PeerResult.Err)?.error?.code, c.getString("name"))
            }
        }
    }
}
