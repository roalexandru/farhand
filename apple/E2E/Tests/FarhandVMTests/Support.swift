import AppKit
import CryptoKit
import E2EProtocol
import FarhandCore
import Foundation
@preconcurrency import WebRTC
import XCTest

/// Talks to FarhandE2EAgent in the VM (forwarded to the host by scripts/e2e-vm.sh).
struct Agent {
    let base: URL

    static var fromEnvironment: Agent? {
        guard let s = ProcessInfo.processInfo.environment["FARHAND_E2E_AGENT"], let u = URL(string: s) else { return nil }
        return Agent(base: u)
    }

    @discardableResult
    func call<Out: Decodable>(_ path: String, _ body: some Encodable = Empty(), as: Out.Type = Out.self, timeout: TimeInterval = 40) throws -> Out {
        var req = URLRequest(url: base.appendingPathComponent(path))
        req.httpMethod = "POST"
        req.httpBody = try JSONEncoder().encode(body)
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = timeout
        let box = ResultBox<(Data, Int)>()
        URLSession.shared.dataTask(with: req) { data, resp, err in
            if let err { box.set(.failure(err)); return }
            box.set(.success((data ?? Data(), (resp as? HTTPURLResponse)?.statusCode ?? 0)))
        }.resume()
        let end = Date().addingTimeInterval(timeout + 1)
        while box.get() == nil, Date() < end { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
        guard let r = box.get() else { throw AgentError("agent \(path): no answer") }
        let (data, status) = try r.get()
        guard status == 200 else {
            let msg = (try? JSONDecoder().decode(AgentError.self, from: data))?.error ?? String(decoding: data, as: UTF8.self)
            throw AgentError("agent \(path) → \(status): \(msg)")
        }
        return try JSONDecoder().decode(Out.self, from: data)
    }

    func post(_ path: String, _ body: some Encodable = Empty()) throws {
        try call(path, body, as: Empty.self)
    }
}

final class ResultBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Result<T, Error>?
    func set(_ v: Result<T, Error>) { lock.withLock { value = v } }
    func get() -> Result<T, Error>? { lock.withLock { value } }
}

final class PairingRecorder: ClientPairingDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var phases: [ClientPairingPhase] = []
    func pairing(_ p: ClientPairing, didChange phase: ClientPairingPhase) { lock.withLock { phases.append(phase) } }
    var last: ClientPairingPhase? { lock.withLock { phases.last } }
}

final class FrameCounter: NSObject, RTCVideoRenderer, @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    private var last: RTCVideoFrame?
    var onFirst: (() -> Void)?
    func setSize(_ size: CGSize) {}
    /// Zoom detail: each frame's size and marker, the newest whole frame and the newest
    /// frame of each area.
    private var log: [(width: Int, height: Int, marker: UInt8?)] = []
    private var byMarker: [UInt8: RTCVideoFrame] = [:]
    private var lastWhole: RTCVideoFrame?
    func renderFrame(_ frame: RTCVideoFrame?) {
        guard let frame else { return }
        let marker: UInt8? = (frame.buffer as? RTCCVPixelBuffer).flatMap { ViewportMarker.read($0.pixelBuffer) }
        let first = lock.withLock { () -> Bool in
            count += 1; last = frame
            log.append((Int(frame.width), Int(frame.height), marker))
            if let marker { byMarker[marker] = frame } else { lastWhole = frame }
            return count == 1
        }
        if first { onFirst?() }
    }
    var frames: Int { lock.withLock { count } }
    var decoded: [(width: Int, height: Int, marker: UInt8?)] { lock.withLock { log } }
    func frame(marker: UInt8?) -> RTCVideoFrame? { lock.withLock { marker.map { byMarker[$0] } ?? lastWhole } }

    /// The first row (from `from`, going down) at column fraction `x` whose luma is over
    /// `threshold`: where the dark pad meets the white text area of the target window.
    static func firstBrightRow(_ frame: RTCVideoFrame, x: Double, from: Int = 0, to: Int? = nil, threshold: UInt8 = 160) -> Int? {
        let i = frame.buffer.toI420()
        let w = Int(i.width), h = Int(i.height), stride = Int(i.strideY)
        let col = min(w - 1, max(0, Int(Double(w) * x)))
        for row in from..<min(h, to ?? h) where i.dataY[row * stride + col] > threshold { return row }
        return nil
    }

    /// Mean brightness (Y, 0–255) of the newest frame, sampled on a grid: what the person
    /// at the client sees now. 0 means black (or no frame yet).
    var luma: Double {
        guard let frame = lock.withLock({ last }) else { return 0 }
        let i420 = frame.buffer.toI420()
        let w = Int(i420.width), h = Int(i420.height), stride = Int(i420.strideY)
        guard w > 0, h > 0 else { return 0 }
        var sum = 0, n = 0
        for y in Swift.stride(from: h / 40, to: h, by: max(1, h / 20)) {
            for x in Swift.stride(from: w / 40, to: w, by: max(1, w / 20)) {
                sum += Int(i420.dataY[y * stride + x]); n += 1
            }
        }
        return n == 0 ? 0 : Double(sum) / Double(n)
    }
}

/// Everything a ClientSession reports, for the tests to poll.
final class SessionRecorder: ClientSessionDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var _phases: [ClientPhase] = []
    private var _messages: [FHChannelMessage] = []
    private var _files: [FileTransferEvent] = []
    private var _stats = SessionStats()
    private var _channelsOpen = false
    let counter = FrameCounter()
    private var track: RTCVideoTrack?

    func client(_ session: ClientSession, didChange phase: ClientPhase) { lock.withLock { _phases.append(phase) } }
    func client(_ session: ClientSession, didReceiveVideo track: RTCVideoTrack) {
        self.track = track
        counter.onFirst = { [weak session] in session?.markFirstFrame() }
        track.add(counter)
    }
    func client(_ session: ClientSession, didReceive message: FHChannelMessage) { lock.withLock { _messages.append(message) } }
    func client(_ session: ClientSession, didUpdate stats: SessionStats) { lock.withLock { _stats = stats } }
    func clientChannelsDidOpen(_ session: ClientSession) { lock.withLock { _channelsOpen = true } }
    func client(_ session: ClientSession, fileEvent event: FileTransferEvent) { lock.withLock { _files.append(event) } }

    var phase: ClientPhase? { lock.withLock { _phases.last } }
    var messages: [FHChannelMessage] { lock.withLock { _messages } }
    var files: [FileTransferEvent] { lock.withLock { _files } }
    var stats: SessionStats { lock.withLock { _stats } }
    var channelsOpen: Bool { lock.withLock { _channelsOpen } }

    var displayList: FHDisplayList? {
        messages.reversed().lazy.compactMap { if case .displayList(let d)? = $0.kind { d } else { nil } }.first
    }
    var hostStatus: FHHostStatus? {
        messages.reversed().lazy.compactMap { if case .hostStatus(let s)? = $0.kind { s } else { nil } }.first
    }
    var features: FHHostFeatures? {
        messages.reversed().lazy.compactMap { if case .hostFeatures(let f)? = $0.kind { f } else { nil } }.first
    }
    var clipboardTexts: [String] { messages.compactMap { if case .clipboard(let c)? = $0.kind { c.text } else { nil } } }
    var terminalOutput: String {
        String(decoding: messages.reduce(into: Data()) { d, m in if case .terminalOutput(let o)? = m.kind { d.append(o.data) } }, as: UTF8.self)
    }
    var isOver: Bool {
        switch phase {
        case .ended?, .failed?: true
        default: false
        }
    }
}

func sha256Hex(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

/// A small opaque PNG of `w`×`h` pixels.
func makePNG(width w: Int, height h: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    for x in 0..<w { for y in 0..<h { rep.setColor(NSColor(red: CGFloat(x) / CGFloat(w), green: 0.5, blue: CGFloat(y) / CGFloat(h), alpha: 1), atX: x, y: y) } }
    return rep.representation(using: .png, properties: [:])!
}
