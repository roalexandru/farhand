package ai.pmnotes.farhand.core

import java.net.Inet4Address
import java.net.Inet6Address
import java.net.InetAddress

/** Addresses a peer may offer (protocol README: peer-chosen addresses). Rejects ones that point back at this device or nowhere. */
object IceCandidatePolicy {
    private val ipv4 = Regex("""^\d{1,3}(\.\d{1,3}){3}$""")

    /** [line] is a "candidate:..." line. An empty line (end of candidates) is not a candidate. */
    fun isAcceptableRemote(line: String): Boolean {
        val parts = line.removePrefix("a=").removePrefix("candidate:").trim().split(Regex("\\s+"))
        if (parts.size < 8) return false
        val addr = parts[4]
        val port = parts[5].toIntOrNull() ?: return false
        if (port <= 0 || port > 65535) return false
        if (addr.endsWith(".local", ignoreCase = true) && !addr.contains(':') && !ipv4.matches(addr)) return addr.length <= 64
        if (!ipv4.matches(addr) && !addr.contains(':')) return false // other host names would need a DNS lookup
        val ip = try { InetAddress.getByName(addr) } catch (_: Exception) { return false }
        if (ip.isAnyLocalAddress || ip.isLoopbackAddress || ip.isMulticastAddress) return false
        if (ip is Inet4Address) {
            val b = ip.address
            if (b[0].toInt() and 0xFF >= 240) return false      // reserved and broadcast
            if (b[0].toInt() == 0) return false
        }
        if (ip is Inet6Address && ip.address.all { it.toInt() == 0 }) return false
        return true
    }
}
