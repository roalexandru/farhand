import Foundation

/// NAT-PMP (RFC 6886) and PCP (RFC 6887) messages for one UDP mapping. Pure encoding
/// and decoding, so it is unit-tested against byte fixtures; `RouterPortMapper` does the I/O.
enum NATPMP {
    static let port: UInt16 = 5351

    /// "What is your external address?" (opcode 0).
    static func externalAddressRequest() -> Data { Data([0, 0]) }

    static func parseExternalAddress(_ d: Data) -> String? {
        let b = [UInt8](d)
        guard b.count >= 12, b[0] == 0, b[1] == 128, b[2] == 0, b[3] == 0 else { return nil }
        return "\(b[8]).\(b[9]).\(b[10]).\(b[11])"
    }

    /// Seconds since the router's mapping table was last reset, from any successful
    /// response (bytes 4-7). It only grows while the router is up.
    static func epoch(_ d: Data) -> UInt32? {
        let b = [UInt8](d)
        guard b.count >= 8, b[0] == 0, b[1] >= 128, b[2] == 0, b[3] == 0 else { return nil }
        return b.be32(4)
    }

    /// Map a UDP port (opcode 1). Lifetime 0 deletes the mapping.
    static func mapUDPRequest(internalPort: UInt16, suggestedExternal: UInt16, lifetime: UInt32) -> Data {
        var d = Data([0, 1, 0, 0])
        d.appendBE(internalPort); d.appendBE(suggestedExternal); d.appendBE(lifetime)
        return d
    }

    struct MapResponse: Equatable { var internalPort: UInt16; var externalPort: UInt16; var lifetime: UInt32 }

    /// A successful answer (result code 0) to the UDP map request (opcode 128 + 1).
    static func parseMapUDP(_ d: Data) -> MapResponse? {
        let b = [UInt8](d)
        guard b.count >= 16, b[0] == 0, b[1] == 129, b[2] == 0, b[3] == 0 else { return nil }
        return MapResponse(internalPort: b.be16(8), externalPort: b.be16(10), lifetime: b.be32(12))
    }

    /// The answer to *this* request: same opcode and the internal port that was asked
    /// for (S6). A mapping (lifetime > 0) must name an external port, and a router never
    /// grants more than a day; a delete (lifetime 0) is answered with lifetime 0.
    static func parseMapUDP(_ d: Data, internalPort: UInt16, requestedLifetime: UInt32) -> MapResponse? {
        guard let m = parseMapUDP(d), m.internalPort == internalPort else { return nil }
        if requestedLifetime == 0 { return m.lifetime == 0 ? m : nil }
        guard m.lifetime > 0, m.lifetime <= maxLifetime, m.externalPort != 0 else { return nil }
        return m
    }

    /// Longest lease taken at face value (RFC 6886 recommends an hour; routers cap at a day).
    static let maxLifetime: UInt32 = 86_400

    /// Any answer to the UDP map request, also a refusal (non-zero result code): the wait
    /// for it can stop.
    static func isMapUDPResponse(_ d: Data) -> Bool {
        d.count >= 4 && d[d.startIndex] == 0 && d[d.startIndex + 1] == 129
    }
}

enum PCP {
    static let version: UInt8 = 2
    static let opMap: UInt8 = 1

    /// A MAP request for UDP. `clientIP` is the Mac's IPv4 address on the router's network.
    /// Lifetime 0 deletes the mapping (same nonce).
    static func mapUDPRequest(clientIP: String, internalPort: UInt16, suggestedExternal: UInt16,
                              lifetime: UInt32, nonce: [UInt8]) -> Data? {
        guard nonce.count == 12, let client = ipv4Mapped(clientIP) else { return nil }
        var d = Data([version, opMap, 0, 0])
        d.appendBE(lifetime)
        d.append(contentsOf: client)
        d.append(contentsOf: nonce)
        d.append(contentsOf: [17, 0, 0, 0])            // protocol UDP + reserved
        d.appendBE(internalPort)
        d.appendBE(suggestedExternal)
        d.append(contentsOf: [UInt8](repeating: 0, count: 16))   // no preferred external address
        return d
    }

    struct MapResponse: Equatable {
        var result: UInt8
        var lifetime: UInt32
        var externalPort: UInt16
        var externalIP: String
    }

    /// nil when it isn't a PCP MAP response for `nonce` (and, when given, for
    /// `internalPort`: the nonce is the authentication, the port ties the answer to the
    /// request). A NAT-PMP-only router answers a PCP request with a version-0 packet: see
    /// `isUnsupportedVersion`.
    static func parseMap(_ d: Data, nonce: [UInt8], internalPort: UInt16? = nil) -> MapResponse? {
        let b = [UInt8](d)
        guard b.count >= 60, b[0] == version, b[1] == (0x80 | opMap) else { return nil }
        guard Array(b[24..<36]) == nonce, b[36] == 17 else { return nil }
        if let internalPort, b.be16(40) != internalPort { return nil }
        let ext = Array(b[44..<60])
        guard ext[0..<10].allSatisfy({ $0 == 0 }), ext[10] == 0xff, ext[11] == 0xff else { return nil }
        return MapResponse(result: b[3], lifetime: b.be32(4), externalPort: b.be16(42),
                           externalIP: "\(ext[12]).\(ext[13]).\(ext[14]).\(ext[15])")
    }

    /// The router speaks NAT-PMP only (RFC 6887 §9: it replies with version 0, result 1).
    static func isUnsupportedVersion(_ d: Data) -> Bool {
        let b = [UInt8](d)
        return b.count >= 4 && b[0] == 0
    }

    static func ipv4Mapped(_ ip: String) -> [UInt8]? {
        let p = ip.split(separator: ".").compactMap { UInt8($0) }
        guard p.count == 4 else { return nil }
        return [UInt8](repeating: 0, count: 10) + [0xff, 0xff] + p
    }
}

extension Data {
    mutating func appendBE(_ v: UInt16) { append(contentsOf: [UInt8(v >> 8), UInt8(v & 0xff)]) }
    mutating func appendBE(_ v: UInt32) { append(contentsOf: [UInt8(v >> 24), UInt8((v >> 16) & 0xff), UInt8((v >> 8) & 0xff), UInt8(v & 0xff)]) }
}

extension Array where Element == UInt8 {
    func be16(_ i: Int) -> UInt16 { UInt16(self[i]) << 8 | UInt16(self[i + 1]) }
    func be32(_ i: Int) -> UInt32 { UInt32(self[i]) << 24 | UInt32(self[i + 1]) << 16 | UInt32(self[i + 2]) << 8 | UInt32(self[i + 3]) }
}
