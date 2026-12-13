package ai.pmnotes.farhand.core

import java.net.URI
import java.net.URLDecoder
import java.net.URLEncoder

class PairingException(val code: String) : Exception(code)

/** The QR payload (protocol README §4). The secret lives in the URL fragment. */
data class PairingInvite(
    val hostDeviceId: String,
    val hostEd25519: ByteArray,
    val hostX25519: ByteArray,
    val inviteSecret: ByteArray,
    val hostName: String,
    val apiBase: String = "",
    val bindsCeremony: Boolean = false,
) {
    /** First 16 bytes of SHA-256("farhand/v1/pairing-window" || 0x00 || secret), sent when joining the room. */
    val windowToken: ByteArray get() = windowToken(inviteSecret)

    companion object {
        const val LINK_HOST = "farhand.pmnotes.ai"
        const val LINK_PATH = "/pair"
        const val MAX_FRAGMENT_BYTES = 2048
        const val MAX_NAME_LENGTH = 64

        fun windowToken(secret: ByteArray): ByteArray =
            sha256(Domain.separated(Domain.PAIRING_WINDOW, secret)).copyOf(16)

        /**
         * Parses a pairing link. Only `https://farhand.pmnotes.ai/pair#...` is an invite: any other
         * scheme or host, credentials, a port or a query make it invalid.
         */
        fun parse(link: String): PairingInvite {
            val trimmed = link.trim()
            val hash = trimmed.indexOf('#')
            if (hash < 0) throw PairingException("malformed")
            val fragment = trimmed.substring(hash + 1)
            if (fragment.isEmpty() || fragment.toByteArray().size > MAX_FRAGMENT_BYTES) throw PairingException("malformed")
            val uri = try { URI(trimmed.substring(0, hash)) } catch (_: Exception) { throw PairingException("malformed") }
            val authorityOk = uri.rawUserInfo == null && uri.port == -1 && uri.rawQuery == null
            val hostOk = uri.host?.lowercase() == LINK_HOST
            val pathOk = uri.path == LINK_PATH || uri.path == "$LINK_PATH/"
            if (uri.scheme?.lowercase() != "https" || !authorityOk || !hostOk || !pathOk) throw PairingException("malformed")

            val params = HashMap<String, String>()
            for (pair in fragment.split('&')) {
                val eq = pair.indexOf('=')
                if (eq <= 0) continue
                val key = pair.substring(0, eq)
                // A repeated key is ambiguous (which one did the Mac write?), so reject the link.
                if (params.containsKey(key)) throw PairingException("malformed")
                params[key] = formDecode(pair.substring(eq + 1))
            }
            if (params["v"] != "1") throw PairingException("unsupported_version")
            val h = params["h"] ?: throw PairingException("malformed")
            val k = params["k"]?.fromBase64Url()
            val x = params["x"]?.fromBase64Url()
            val s = params["s"]?.fromBase64Url()
            if (k == null || x == null || s == null || k.size != 32 || x.size != 32 || s.size != 16) throw PairingException("malformed")
            if (DeviceId.from(k) != h) throw PairingException("device_id_mismatch")
            return PairingInvite(h, k, x, s, sanitizedName(params["n"] ?: ""), params["u"] ?: "", params["b"] == "1")
        }

        /** Makes a peer-supplied name safe to show: no control or bidi characters, collapsed spaces, capped length. */
        fun sanitizedName(raw: String, fallback: String = "Mac"): String {
            val banned = setOf(0x200E, 0x200F, 0x202A, 0x202B, 0x202C, 0x202D, 0x202E, 0x2066, 0x2067, 0x2068, 0x2069, 0x061C, 0xFEFF, 0x200B, 0x200C, 0x200D)
            val sb = StringBuilder()
            raw.codePoints().forEach { cp ->
                when {
                    cp in banned -> {}
                    Character.isISOControl(cp) || cp == 0x2028 || cp == 0x2029 -> sb.append(' ')
                    else -> sb.appendCodePoint(cp)
                }
            }
            val collapsed = sb.toString().split(Regex("\\s+")).filter { it.isNotEmpty() }.joinToString(" ")
            val capped = collapsed.codePoints().limit(MAX_NAME_LENGTH.toLong()).toArray()
                .joinToString("") { String(Character.toChars(it)) }.trim()
            return capped.ifEmpty { fallback }
        }

        fun formDecode(s: String): String = try { URLDecoder.decode(s, "UTF-8") } catch (_: Exception) { s }
        fun formEncode(s: String): String = URLEncoder.encode(s, "UTF-8")
    }

    override fun equals(other: Any?) = other is PairingInvite && hostDeviceId == other.hostDeviceId &&
        hostEd25519.contentEquals(other.hostEd25519) && hostX25519.contentEquals(other.hostX25519) &&
        inviteSecret.contentEquals(other.inviteSecret) && hostName == other.hostName && apiBase == other.apiBase &&
        bindsCeremony == other.bindsCeremony

    override fun hashCode() = hostDeviceId.hashCode()
}
