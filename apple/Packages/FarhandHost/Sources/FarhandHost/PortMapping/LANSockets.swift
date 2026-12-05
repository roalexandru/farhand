import Darwin
import Foundation

/// Small blocking socket helpers for talking to the router (UDP for PCP, NAT-PMP and
/// SSDP; TCP for UPnP's HTTP). Every call has a deadline. Run them off the main thread.
enum LANSocket {
    static func address(_ ip: String, _ port: UInt16) -> sockaddr_in? {
        var a = sockaddr_in()
        a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        a.sin_family = sa_family_t(AF_INET)
        a.sin_port = port.bigEndian
        guard inet_pton(AF_INET, ip, &a.sin_addr) == 1 else { return nil }
        return a
    }

    static func ipString(_ a: sockaddr_in) -> String {
        var addr = a.sin_addr
        var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        inet_ntop(AF_INET, &addr, &buf, socklen_t(buf.count))
        return String(cString: buf)
    }

    /// A UDP socket bound to `ip` (port chosen by the system), so the router sees the
    /// request come from the address being mapped.
    static func udp(bindTo ip: String) -> Int32? {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return nil }
        guard var local = address(ip, 0), withSockaddr(&local, { bind(fd, $0, $1) }) == 0 else { close(fd); return nil }
        return fd
    }

    @discardableResult
    static func send(_ fd: Int32, _ data: Data, to ip: String, _ port: UInt16) -> Bool {
        guard var dest = address(ip, port) else { return false }
        let n = data.withUnsafeBytes { buf in
            withSockaddr(&dest) { sendto(fd, buf.baseAddress, buf.count, 0, $0, $1) }
        }
        return n == data.count
    }

    /// Ties `fd` to one peer: the kernel then delivers only datagrams from that address
    /// and port, and reports its ICMP errors. Another device on the LAN would have to
    /// forge the router's address *and* guess this socket's port to answer in its place.
    static func connectUDP(_ fd: Int32, to ip: String, _ port: UInt16) -> Bool {
        guard var dest = address(ip, port) else { return false }
        return withSockaddr(&dest) { Darwin.connect(fd, $0, $1) } == 0
    }

    /// The next datagram before `deadline`, with the sender's address.
    static func receive(_ fd: Int32, until deadline: Date) -> (data: Data, from: String)? {
        while true {
            let ms = Int32(max(0, deadline.timeIntervalSinceNow * 1000))
            guard ms > 0, waitReadable(fd, ms: ms) else { return nil }
            var buf = [UInt8](repeating: 0, count: 2048)
            var from = sockaddr_in()
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            let n = withUnsafeMutablePointer(to: &from) { p in
                p.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(fd, &buf, buf.count, 0, $0, &len) }
            }
            if n > 0 { return (Data(buf[0..<n]), ipString(from)) }
            if n < 0, errno != EINTR, errno != EAGAIN { return nil }
        }
    }

    /// Sends `request` and waits for an answer from `ip`, retrying with RFC 6886-style
    /// doubling waits (250 ms, 500 ms, …). `accept` filters out unrelated packets.
    static func exchange(_ request: Data, with ip: String, port: UInt16, bindTo local: String,
                         waits: [TimeInterval], accept: (Data) -> Bool) -> Data? {
        guard let fd = udp(bindTo: local) else { return nil }
        defer { close(fd) }
        // Connected to the router's port: answers from anywhere else never arrive (S6).
        guard connectUDP(fd, to: ip, port) else { return nil }
        for wait in waits {
            let sent = request.withUnsafeBytes { Darwin.send(fd, $0.baseAddress, $0.count, 0) }
            // A refused port (ICMP) shows up as an error on the next call: nothing listens there.
            guard sent == request.count else { return nil }
            let deadline = Date().addingTimeInterval(wait)
            while let r = receive(fd, until: deadline) {
                if r.from == ip, accept(r.data) { return r.data }
            }
        }
        return nil
    }

    /// One HTTP/1.1 request over TCP (`Connection: close`). Returns the raw response.
    static func http(host: String, port: UInt16, request: Data, timeout: TimeInterval) -> Data? {
        let deadline = Date().addingTimeInterval(timeout)
        let fd = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        guard var dest = address(host, port) else { return nil }
        if withSockaddr(&dest, { connect(fd, $0, $1) }) != 0 {
            guard errno == EINPROGRESS, waitWritable(fd, until: deadline) else { return nil }
            var err: Int32 = 0
            var len = socklen_t(MemoryLayout<Int32>.size)
            guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &err, &len) == 0, err == 0 else { return nil }
        }
        var sent = 0
        while sent < request.count {
            guard waitWritable(fd, until: deadline) else { return nil }
            let n = request.withUnsafeBytes { Darwin.send(fd, $0.baseAddress! + sent, request.count - sent, 0) }
            if n > 0 { sent += n } else if errno != EAGAIN && errno != EINTR { return nil }
        }
        var out = Data()
        var buf = [UInt8](repeating: 0, count: 8192)
        while out.count < 1 << 20 {
            let ms = Int32(max(0, deadline.timeIntervalSinceNow * 1000))
            guard ms > 0, waitReadable(fd, ms: ms) else { return HTTPResponse.isComplete(out) ? out : nil }
            let n = recv(fd, &buf, buf.count, 0)
            if n > 0 { out.append(contentsOf: buf[0..<n]); continue }
            if n == 0 { return out }
            if errno != EAGAIN && errno != EINTR { return out.isEmpty ? nil : out }
        }
        return out
    }

    private static func waitReadable(_ fd: Int32, ms: Int32) -> Bool {
        var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        return poll(&p, 1, ms) > 0
    }

    private static func waitWritable(_ fd: Int32, until deadline: Date) -> Bool {
        let ms = Int32(max(0, deadline.timeIntervalSinceNow * 1000))
        var p = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        return ms > 0 && poll(&p, 1, ms) > 0
    }

    private static func withSockaddr<R>(_ a: inout sockaddr_in, _ body: (UnsafePointer<sockaddr>, socklen_t) -> R) -> R {
        withUnsafePointer(to: &a) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
    }
}

/// Parses the HTTP/1.1 responses a router's UPnP server sends (Content-Length, chunked,
/// or read to close).
enum HTTPResponse {
    static func parse(_ raw: Data) -> (status: Int, body: Data)? {
        guard let split = raw.range(of: Data("\r\n\r\n".utf8)),
              let head = String(data: raw[raw.startIndex..<split.lowerBound], encoding: .utf8) else { return nil }
        let lines = head.components(separatedBy: "\r\n")
        let statusParts = lines.first?.split(separator: " ") ?? []
        guard statusParts.count >= 2, statusParts[0].hasPrefix("HTTP/"), let status = Int(statusParts[1]) else { return nil }
        var headers: [String: String] = [:]
        for l in lines.dropFirst() {
            guard let c = l.firstIndex(of: ":") else { continue }
            headers[l[..<c].lowercased()] = l[l.index(after: c)...].trimmingCharacters(in: .whitespaces)
        }
        var body = Data(raw[split.upperBound...])
        if headers["transfer-encoding"]?.lowercased().contains("chunked") == true {
            guard let decoded = dechunk(body) else { return nil }
            body = decoded
        } else if let value = headers["content-length"] {
            // The router's number, so checked before use: a negative one would trap in
            // prefix(_:), and one past what arrived isn't a whole response (S5).
            guard let len = Int(value), len >= 0, len <= body.count else { return nil }
            body = body.prefix(len)
        }
        guard body.count <= maxBodyBytes else { return nil }
        return (status, body)
    }

    /// Whether `raw` already holds a whole response (for servers that keep the socket open).
    static func isComplete(_ raw: Data) -> Bool {
        guard let split = raw.range(of: Data("\r\n\r\n".utf8)),
              let head = String(data: raw[raw.startIndex..<split.lowerBound], encoding: .utf8)?.lowercased() else { return false }
        if head.contains("transfer-encoding: chunked") { return dechunk(Data(raw[split.upperBound...])) != nil }
        return parse(raw) != nil && head.contains("content-length:")
    }

    /// The most a response body may hold (what `LANSocket.http` reads at most): a UPnP
    /// description or SOAP answer is a few kilobytes.
    static let maxBodyBytes = 1 << 20

    /// Decodes a chunked body. Sizes come from the router: a negative or huge one (which
    /// `Int(_:radix:)` accepts, e.g. "-1" or "7fffffffffffffff") must not reach index
    /// arithmetic, where `size + 2` overflows or the range runs backwards and traps (S5).
    static func dechunk(_ d: Data) -> Data? {
        var out = Data()
        var i = d.startIndex
        while true {
            guard i <= d.endIndex, let eol = d.range(of: Data("\r\n".utf8), in: i..<d.endIndex),
                  let line = String(data: d[i..<eol.lowerBound], encoding: .ascii),
                  let size = Int(line.split(separator: ";").first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? "", radix: 16),
                  size >= 0, size <= maxBodyBytes
            else { return nil }
            let start = eol.upperBound
            if size == 0 { return out }
            // size is at most 1 MiB here, so size + 2 can't overflow.
            guard d.distance(from: start, to: d.endIndex) >= size + 2, out.count + size <= maxBodyBytes else { return nil }
            let end = d.index(start, offsetBy: size)
            out.append(d[start..<end])
            i = d.index(end, offsetBy: 2)
        }
    }
}
