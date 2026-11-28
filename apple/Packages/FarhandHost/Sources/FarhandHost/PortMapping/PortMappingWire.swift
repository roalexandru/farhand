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

    /// Map a UDP port (opcode 1). Lifetime 0 deletes the mapping.
    static func mapUDPRequest(internalPort: UInt16, suggestedExternal: UInt16, lifetime: UInt32) -> Data {
        var d = Data([0, 1, 0, 0])
        d.appendBE(internalPort); d.appendBE(suggestedExternal); d.appendBE(lifetime)
        return d
    }

    struct MapResponse: Equatable { var internalPort: UInt16; var externalPort: UInt16; var lifetime: UInt32 }

    static func parseMapUDP(_ d: Data) -> MapResponse? {
        let b = [UInt8](d)
        guard b.count >= 16, b[0] == 0, b[1] == 129, b[2] == 0, b[3] == 0 else { return nil }
        return MapResponse(internalPort: b.be16(8), externalPort: b.be16(10), lifetime: b.be32(12))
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

    /// nil when it isn't a PCP MAP response for `nonce`. A NAT-PMP-only router answers a
    /// PCP request with a version-0 packet: see `isUnsupportedVersion`.
    static func parseMap(_ d: Data, nonce: [UInt8]) -> MapResponse? {
        let b = [UInt8](d)
        guard b.count >= 60, b[0] == version, b[1] == (0x80 | opMap) else { return nil }
        guard Array(b[24..<36]) == nonce, b[36] == 17 else { return nil }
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
