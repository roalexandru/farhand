import Foundation
import Network

/// A tiny HTTP/1.1 server on 127.0.0.1 only: one request per connection, JSON in and out.
/// Handlers run on the main queue (AppKit and Accessibility need it).
///
/// The test scripts reach it through an SSH port forward on the developer's Mac, where a web
/// page could also POST to 127.0.0.1. So anything a browser sends is refused: a request with
/// an Origin or Sec-Fetch-Site header, or a Host that isn't this loopback port (DNS rebinding).
final class HTTPServer {
    typealias Handler = (_ method: String, _ path: String, _ body: Data) -> (Int, Data)
    private let listener: NWListener
    private let handler: Handler
    private let port: UInt16

    init(port: UInt16, handler: @escaping Handler) throws {
        self.port = port
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!)
        params.allowLocalEndpointReuse = true
        listener = try NWListener(using: params)
        self.handler = handler
    }

    func start() {
        listener.newConnectionHandler = { [weak self] c in self?.serve(c) }
        listener.stateUpdateHandler = { state in
            if case .failed(let e) = state { FileHandle.standardError.write("listener failed: \(e)\n".data(using: .utf8)!); exit(1) }
        }
        listener.start(queue: .global())
    }

    private func serve(_ c: NWConnection) {
        c.start(queue: .global())
        read(c, buffer: Data())
    }

    private func read(_ c: NWConnection, buffer: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, done, error in
            guard let self else { return }
            var buf = buffer
            if let data { buf.append(data) }
            if let req = Self.parse(buf) {
                guard Self.isFromTestTool(req.headers, port: self.port) else {
                    let head = "HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                    c.send(content: head.data(using: .utf8)!, completion: .contentProcessed { _ in c.cancel() })
                    return
                }
                DispatchQueue.main.async {
                    let (status, body) = self.handler(req.method, req.path, req.body)
                    var head = "HTTP/1.1 \(status) \(status == 200 ? "OK" : "Error")\r\n"
                    head += "Content-Type: application/json\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
                    c.send(content: head.data(using: .utf8)! + body, completion: .contentProcessed { _ in c.cancel() })
                }
            } else if done || error != nil {
                c.cancel()
            } else {
                self.read(c, buffer: buf)
            }
        }
    }

    /// Returns the request once headers and the whole body have arrived.
    static func parse(_ buf: Data) -> (method: String, path: String, headers: [String: String], body: Data)? {
        guard let sep = buf.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        guard let head = String(data: buf[..<sep.lowerBound], encoding: .utf8) else { return nil }
        let lines = head.components(separatedBy: "\r\n")
        let parts = lines.first?.split(separator: " ") ?? []
        guard parts.count >= 2 else { return nil }
        var headers: [String: String] = [:]
        for l in lines.dropFirst() {
            guard let colon = l.firstIndex(of: ":") else { continue }
            headers[l[..<colon].lowercased()] = l[l.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let length = max(0, headers["content-length"].flatMap { Int($0) } ?? 0)
        let body = buf[sep.upperBound...]
        guard body.count >= length else { return nil }
        let path = String(parts[1]).components(separatedBy: "?")[0]
        return (String(parts[0]), path, headers, Data(body.prefix(length)))
    }

    /// curl and URLSession send neither Origin nor Sec-Fetch-Site; every browser does on a
    /// cross-site POST. The Host must name this loopback port.
    static func isFromTestTool(_ headers: [String: String], port: UInt16) -> Bool {
        if headers["origin"] != nil || headers["sec-fetch-site"] != nil { return false }
        guard let host = headers["host"]?.lowercased() else { return false }
        return host == "127.0.0.1:\(port)" || host == "localhost:\(port)"
    }
}
