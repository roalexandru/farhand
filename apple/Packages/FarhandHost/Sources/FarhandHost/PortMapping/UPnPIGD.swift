import Foundation

/// UPnP Internet Gateway Device: SSDP discovery, the device description and the SOAP
/// calls for one UDP mapping. Parsing and message building are pure (unit-tested);
/// `RouterPortMapper` does the I/O.
enum UPnPIGD {
    static let ssdpAddress = "239.255.255.250"
    static let ssdpPort: UInt16 = 1900
    static let searchTargets = [
        "urn:schemas-upnp-org:device:InternetGatewayDevice:2",
        "urn:schemas-upnp-org:device:InternetGatewayDevice:1",
    ]

    static func search(_ st: String) -> Data {
        Data("M-SEARCH * HTTP/1.1\r\nHOST: 239.255.255.250:1900\r\nMAN: \"ssdp:discover\"\r\nMX: 1\r\nST: \(st)\r\n\r\n".utf8)
    }

    /// The LOCATION header of an SSDP response, if it announces an IGD.
    static func location(fromSSDP response: String) -> URL? {
        var loc: String?, st = ""
        for line in response.components(separatedBy: "\r\n") {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if key == "location" { loc = value }
            if key == "st" || key == "nt" { st = value }
        }
        guard st.contains("InternetGatewayDevice"), let loc, let url = URL(string: loc),
              url.scheme == "http" else { return nil }
        return url
    }

    struct Service: Equatable { var type: String; var controlURL: URL }

    static let connectionServices = ["WANIPConnection:2", "WANIPConnection:1", "WANPPPConnection:1"]

    /// The WAN connection service (and its absolute control URL) from a device description.
    static func connectionService(fromDescription xml: Data, base: URL) -> Service? {
        let p = DescriptionParser()
        let parser = XMLParser(data: xml)
        parser.delegate = p
        guard parser.parse() else { return nil }
        let root = p.urlBase.flatMap { URL(string: $0) } ?? base
        for wanted in connectionServices {
            if let s = p.services.first(where: { $0.type.hasSuffix(wanted) }),
               let url = URL(string: s.control, relativeTo: root)?.absoluteURL {
                return Service(type: s.type, controlURL: url)
            }
        }
        return nil
    }

    private final class DescriptionParser: NSObject, XMLParserDelegate {
        var services: [(type: String, control: String)] = []
        var urlBase: String?
        private var text = ""
        private var inService = false
        private var type = "", control = ""

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
            text = ""
            if name == "service" { inService = true; type = ""; control = "" }
        }
        func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }
        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
            switch name {
            case "URLBase": urlBase = t
            case "serviceType" where inService: type = t
            case "controlURL" where inService: control = t
            case "service":
                if !type.isEmpty, !control.isEmpty { services.append((type, control)) }
                inService = false
            default: break
            }
            text = ""
        }
    }

    static func soap(_ action: String, service: String, _ args: [(String, String)]) -> (body: Data, soapAction: String) {
        let inner = args.map { "<\($0.0)>\(xmlEscape($0.1))</\($0.0)>" }.joined()
        let body = """
        <?xml version="1.0"?>\
        <s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">\
        <s:Body><u:\(action) xmlns:u="\(service)">\(inner)</u:\(action)></s:Body></s:Envelope>
        """
        return (Data(body.utf8), "\"\(service)#\(action)\"")
    }

    static func addPortMapping(service: String, externalPort: UInt16, internalPort: UInt16, client: String, lease: UInt32) -> (body: Data, soapAction: String) {
        soap("AddPortMapping", service: service, [
            ("NewRemoteHost", ""), ("NewExternalPort", String(externalPort)), ("NewProtocol", "UDP"),
            ("NewInternalPort", String(internalPort)), ("NewInternalClient", client), ("NewEnabled", "1"),
            ("NewPortMappingDescription", "Farhand"), ("NewLeaseDuration", String(lease)),
        ])
    }

    static func deletePortMapping(service: String, externalPort: UInt16) -> (body: Data, soapAction: String) {
        soap("DeletePortMapping", service: service, [("NewRemoteHost", ""), ("NewExternalPort", String(externalPort)), ("NewProtocol", "UDP")])
    }

    static func getExternalIP(service: String) -> (body: Data, soapAction: String) {
        soap("GetExternalIPAddress", service: service, [])
    }

    /// The value of `<tag>` in a SOAP response (namespace prefixes ignored).
    static func value(_ tag: String, in xml: String) -> String? {
        guard let open = xml.range(of: "<\(tag)>") ?? xml.range(of: ":\(tag)>"),
              let close = xml.range(of: "</", range: open.upperBound..<xml.endIndex) else { return nil }
        return String(xml[open.upperBound..<close.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// UPnP error code from a SOAP fault (718 = conflict with an existing mapping).
    static func errorCode(in xml: String) -> Int? { value("errorCode", in: xml).flatMap(Int.init) }

    static func xmlEscape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }
}
