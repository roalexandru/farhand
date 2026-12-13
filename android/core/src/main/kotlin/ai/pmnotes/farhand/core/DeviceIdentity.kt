package ai.pmnotes.farhand.core

import farhand.v1.Common

/** Where the identity's secret keys live. The app supplies one backed by the Android Keystore. */
interface SecretStore {
    fun load(): StoredKeys?
    fun save(keys: StoredKeys)
}

class StoredKeys(val ed25519Seed: ByteArray, val x25519Private: ByteArray)

/** This device: an Ed25519 signing key and an X25519 key (protocol README §1). */
class DeviceIdentity(private val keys: StoredKeys) {
    val ed25519Public: ByteArray = Ed25519.publicFromSeed(keys.ed25519Seed)
    val x25519Public: ByteArray = X25519.publicFromPrivate(keys.x25519Private)
    val deviceId: String = DeviceId.from(ed25519Public)

    fun deviceKeys(): Common.DeviceKeys = Common.DeviceKeys.newBuilder()
        .setEd25519(com.google.protobuf.ByteString.copyFrom(ed25519Public))
        .setX25519(com.google.protobuf.ByteString.copyFrom(x25519Public))
        .build()

    fun sign(message: ByteArray): ByteArray = Ed25519.sign(keys.ed25519Seed, message)

    fun sharedSecret(peerX25519: ByteArray): ByteArray = X25519.agree(keys.x25519Private, peerX25519)

    companion object {
        /** Loads the stored identity, creating and saving one on first run. */
        fun loadOrCreate(store: SecretStore): DeviceIdentity {
            val existing = store.load()
            if (existing != null) return DeviceIdentity(existing)
            val fresh = StoredKeys(Rand.bytes(32), Rand.bytes(32))
            store.save(fresh)
            return DeviceIdentity(fresh)
        }
    }
}
