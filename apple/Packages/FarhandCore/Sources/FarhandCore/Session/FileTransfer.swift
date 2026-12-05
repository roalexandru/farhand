import CryptoKit
import UniformTypeIdentifiers
import Foundation
import os

/// Limits for file transfer (README §6, Files). Everything a peer sends is checked
/// against these before it touches the disk.
public enum FileLimits {
    /// Data per FileChunk.
    public static let chunkBytes = 64 * 1024
    /// Largest file accepted.
    public static let maxFileBytes: UInt64 = 16 << 30
    /// Largest clipboard image (kept in memory until complete, one at a time). Lower on
    /// iPhone and iPad, where the app has much less memory to spare.
    #if os(iOS)
    public static let maxClipboardBytes: UInt64 = 32 << 20
    #else
    public static let maxClipboardBytes: UInt64 = 64 << 20
    #endif
    /// Free space that must remain after everything being received has arrived.
    public static let freeSpaceMargin: UInt64 = 100 << 20
    /// Files received at once (each one keeps a file open).
    public static let maxConcurrentIncoming = 8
    /// The sender stops reading while this much is queued on the channel, and resumes
    /// below `lowWater`.
    public static let highWater: UInt64 = 1 << 20
    public static let lowWater: UInt64 = 256 << 10
    public static let maxNameBytes = 4096
    public static let maxMimeBytes = 255
    public static let maxReasonUTF16 = 300
}

/// Which side picks a transfer id: clients use odd ids, hosts even ones, so a FileCancel
/// always names one transfer (README §6, Files). 0 answers a FileRequest.
public enum FileIDSpace: Sendable {
    case client, host
    var first: UInt32 { self == .client ? 1 : 2 }
    func owns(_ id: UInt32) -> Bool { id != 0 && (id % 2 == 1) == (self == .client) }
}

/// Peer-chosen file names (security review style, like `PeerName`): only the last path
/// component survives, without control or bidi/format characters, never hidden or empty.
public enum FileName {
    public static let fallback = "File"
    public static let maxLength = 200

    public static func sanitize(_ raw: String) -> String {
        let last = raw.split(whereSeparator: { $0 == "/" || $0 == "\\" || $0 == ":" }).last.map(String.init) ?? ""
        var scalars = String.UnicodeScalarView()
        for u in last.unicodeScalars {
            switch u.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator, .privateUse, .unassigned, .surrogate: continue
            default: scalars.append(u)
            }
        }
        var s = String(scalars).trimmingCharacters(in: .whitespaces)
        while s.hasPrefix(".") { s.removeFirst() }
        if s.count > maxLength {
            let ext = (s as NSString).pathExtension
            let keep = maxLength - (ext.isEmpty ? 0 : ext.count + 1)
            s = String(s.prefix(keep)) + (ext.isEmpty || ext.count > 20 ? "" : ".\(ext)")
        }
        return s.isEmpty ? fallback : s
    }

    /// `name` in `dir`, or "name 2.ext", "name 3.ext"... if taken.
    public static func unique(_ name: String, in dir: URL, fileManager: FileManager = .default) -> URL {
        let base = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        var candidate = dir.appendingPathComponent(name)
        var n = 2
        while fileManager.fileExists(atPath: candidate.path) {
            candidate = dir.appendingPathComponent(ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)")
            n += 1
        }
        return candidate
    }
}

public struct FileTransferProgress: Equatable, Sendable {
    public enum Direction: Sendable { case sending, receiving }
    public var id: UInt32
    public var name: String
    public var size: UInt64
    public var done: UInt64
    public var direction: Direction
    public var index: Int
    public var count: Int

    public var fraction: Double { size == 0 ? 1 : min(1, Double(done) / Double(size)) }
}

public enum FileTransferEvent: Sendable {
    case progress(FileTransferProgress)
    /// A file arrived complete and verified (size and SHA-256), saved at `url`.
    case receivedFile(url: URL, name: String, index: Int, count: Int)
    /// Clipboard data (an image) arrived complete and verified.
    case receivedClipboard(data: Data, mimeType: String)
    case sent(name: String, index: Int, count: Int)
    /// A transfer stopped. `byPeer`: the other side cancelled or refused it.
    case failed(name: String, reason: String, direction: FileTransferProgress.Direction, byPeer: Bool)
    /// The host answered a FileRequest with nothing to send (FileCancel id 0).
    case notice(String)
}

/// What a client lets its host send (README §6, Files). A host has no reason to send a
/// file on its own: files, and a copied image, come only as the answer to this client's
/// FileRequest. Without this a paired Mac could fill the device's storage or replace its
/// clipboard whenever a session is open.
struct HostFileGate {
    /// How long after a FileRequest its answer may start.
    static let answerWindow: TimeInterval = 10
    /// A host sends the files of one answer one after another: each must start this soon
    /// after the one before it last moved.
    static let nextFileWindow: TimeInterval = 30

    private var requestedAt: Date?
    /// The answer's remaining files: how many it said there are, and the next index.
    private var batch: (count: UInt32, next: UInt32)?
    private var lastActivity = Date.distantPast

    private func pending(_ now: Date) -> Bool {
        requestedAt.map { now.timeIntervalSince($0) <= Self.answerWindow && now >= $0 } ?? false
    }

    /// This client just sent a FileRequest.
    mutating func requested(now: Date = Date()) { requestedAt = now }

    /// The host answered that it has nothing to send.
    mutating func answered() { requestedAt = nil }

    /// Data of an accepted file arrived: its successor may follow it.
    mutating func activity(now: Date = Date()) { if batch != nil { lastActivity = now } }

    /// Why `o` is refused, or nil to accept it. `clipboardShared`: this device takes
    /// what is copied on the Mac without asking each time (Share Clipboard).
    mutating func refusal(for o: FHFileOffer, clipboardShared: Bool, now: Date = Date()) -> String? {
        if o.purpose == .clipboard {
            if pending(now) { requestedAt = nil; return nil }
            return clipboardShared ? nil : "This device didn't ask for the Mac's clipboard."
        }
        if let b = batch, o.count == b.count, o.index >= b.next, o.index < b.count,
           now.timeIntervalSince(lastActivity) <= Self.nextFileWindow {
            batch = o.index + 1 < b.count ? (b.count, o.index + 1) : nil
            lastActivity = now
            return nil
        }
        guard pending(now) else { return "This device didn't ask for that file." }
        requestedAt = nil
        batch = o.index + 1 < o.count ? (o.count, o.index + 1) : nil
        lastActivity = now
        return nil
    }
}

/// One session's file transfers, both directions. Every method must be called on
/// `queue`; `events` is called on it too.
public final class FileTransfer: @unchecked Sendable {
    /// Marks a received file as downloaded from elsewhere, as browsers do, so Gatekeeper
    /// checks it before it first opens. Done on the partial file, before it gets its name.
    static func quarantine(_ url: URL) throws {
        #if os(macOS)
        var values = URLResourceValues()
        values.quarantineProperties = [
            kLSQuarantineTypeKey as String: kLSQuarantineTypeOtherDownload as String,
            kLSQuarantineAgentNameKey as String: "Farhand",
        ]
        var target = url
        try target.setResourceValues(values)
        #endif
    }

    public enum Item: Sendable {
        case file(URL)
        case data(Data, name: String, mimeType: String)
    }

    private struct Outgoing {
        var offer: FHFileOffer
        var source: Item
        var handle: FileHandle?
        var sent: UInt64 = 0
        var hasher = SHA256()
    }

    private struct Incoming {
        var offer: FHFileOffer
        var name: String
        var received: UInt64 = 0
        var hasher = SHA256()
        var handle: FileHandle?
        var partURL: URL?
        var directory: URL?
        var memory: Data?
    }

    public let queue: DispatchQueue
    private let space: FileIDSpace
    private let sendMessage: (FHChannelMessage) -> Bool
    private let bufferedAmount: () -> UInt64
    private let events: (FileTransferEvent) -> Void
    private let log = Logger(subsystem: "ai.pmnotes.farhand", category: "files")
    /// Where SAVE files go; nil refuses them. Read for each offer.
    public var incomingDirectory: () -> URL? = { nil }
    /// A reason to refuse an incoming offer, or nil to accept it.
    public var refusal: (FHFileOffer) -> String? = { _ in nil }
    /// Free bytes on the volume of a folder (tests replace it).
    var freeSpace: (URL) -> UInt64? = { dir in
        (try? dir.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage.map { UInt64(max(0, $0)) }
    }

    private var nextID: UInt32
    private var queued: [Outgoing] = []
    private var current: Outgoing?
    /// Sent completely, waiting for the receiver's FileEnd (kept) or FileCancel (refused).
    private var awaiting: [UInt32: FHFileOffer] = [:]
    private var incoming: [UInt32: Incoming] = [:]
    private var pumpScheduled = false
    private var lastProgress: [UInt32: Date] = [:]
    private var closed = false

    public init(space: FileIDSpace, queue: DispatchQueue, send: @escaping (FHChannelMessage) -> Bool,
                bufferedAmount: @escaping () -> UInt64, events: @escaping (FileTransferEvent) -> Void) {
        self.space = space
        self.queue = queue
        self.sendMessage = send
        self.bufferedAmount = bufferedAmount
        self.events = events
        self.nextID = space.first
    }

    /// True while anything is being sent or received.
    public var isBusy: Bool { current != nil || !queued.isEmpty || !incoming.isEmpty || !awaiting.isEmpty }

    // MARK: sending

    /// Queues files (SAVE) or clipboard data (CLIPBOARD) for sending, as one group.
    public func send(_ items: [Item], purpose: FHFilePurpose = .save) {
        guard !closed, !items.isEmpty else { return }
        var batch: [Outgoing] = []
        for (i, item) in items.enumerated() {
            var o = FHFileOffer()
            o.id = nextID
            nextID &+= 2
            if nextID == 0 || !space.owns(nextID) { nextID = space.first }
            o.purpose = purpose
            o.index = UInt32(i)
            o.count = UInt32(items.count)
            switch item {
            case .file(let url):
                let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .contentTypeKey])
                guard values?.isRegularFile == true, let size = values?.fileSize else {
                    events(.failed(name: url.lastPathComponent, reason: "Only files can be sent, not folders.", direction: .sending, byPeer: false))
                    continue
                }
                o.name = url.lastPathComponent
                o.size = UInt64(size)
                o.mimeType = values?.contentType?.preferredMIMEType ?? "application/octet-stream"
            case .data(let d, let name, let mime):
                o.name = name
                o.size = UInt64(d.count)
                o.mimeType = mime
            }
            batch.append(Outgoing(offer: o, source: item))
        }
        queued.append(contentsOf: batch)
        pump()
    }

    private func startNext() -> Bool {
        while current == nil, !queued.isEmpty {
            var o = queued.removeFirst()
            if case .file(let url) = o.source {
                guard let h = try? FileHandle(forReadingFrom: url) else {
                    events(.failed(name: o.offer.name, reason: "Couldn't read the file.", direction: .sending, byPeer: false))
                    continue
                }
                o.handle = h
            }
            var m = FHChannelMessage()
            m.fileOffer = o.offer
            guard sendMessage(m) else {
                try? o.handle?.close()
                fail(all: "The connection closed.")
                return false
            }
            current = o
            report(o.offer, done: 0, direction: .sending, force: true)
        }
        return current != nil
    }

    /// Sends chunks while the channel has room; reschedules itself while it is full.
    private func pump() {
        guard !closed else { return }
        while startNext() {
            guard bufferedAmount() < FileLimits.highWater else { return schedulePump() }
            guard var o = current else { return }
            let remaining = o.offer.size - o.sent
            if remaining == 0 {
                var e = FHFileEnd()
                e.id = o.offer.id
                e.sha256 = Data(o.hasher.finalize())
                var m = FHChannelMessage()
                m.fileEnd = e
                _ = sendMessage(m)
                try? o.handle?.close()
                current = nil
                awaiting[o.offer.id] = o.offer
                report(o.offer, done: o.offer.size, direction: .sending, force: true)
                continue
            }
            let n = Int(min(UInt64(FileLimits.chunkBytes), remaining))
            let data: Data
            switch o.source {
            case .file:
                guard let d = try? o.handle?.read(upToCount: n), !d.isEmpty else {
                    cancelOutgoing(reason: "The file changed or couldn't be read while sending.", notifyPeer: true)
                    continue
                }
                data = d
            case .data(let d, _, _):
                let start = d.startIndex + Int(o.sent)
                data = d[start..<(start + n)]
            }
            o.hasher.update(data: data)
            var c = FHFileChunk()
            c.id = o.offer.id
            c.offset = o.sent
            c.data = data
            var m = FHChannelMessage()
            m.fileChunk = c
            guard sendMessage(m) else { return fail(all: "The connection closed.") }
            o.sent += UInt64(data.count)
            current = o
            report(o.offer, done: o.sent, direction: .sending, force: false)
        }
    }

    private func schedulePump() {
        guard !pumpScheduled else { return }
        pumpScheduled = true
        queue.asyncAfter(deadline: .now() + .milliseconds(5)) { [weak self] in
            guard let self else { return }
            self.pumpScheduled = false
            if self.bufferedAmount() < FileLimits.lowWater { self.pump() } else { self.schedulePump() }
        }
    }

    private func cancelOutgoing(reason: String, notifyPeer: Bool, byPeer: Bool = false) {
        guard let o = current else { return }
        try? o.handle?.close()
        current = nil
        if notifyPeer { sendCancel(o.offer.id, reason) }
        events(.failed(name: o.offer.name, reason: reason, direction: .sending, byPeer: byPeer))
    }

    private func fail(all reason: String) {
        if let o = current {
            try? o.handle?.close()
            events(.failed(name: o.offer.name, reason: reason, direction: .sending, byPeer: false))
        }
        current = nil
        for o in queued { events(.failed(name: o.offer.name, reason: reason, direction: .sending, byPeer: false)) }
        queued.removeAll()
    }

    // MARK: receiving

    /// Handles FileOffer, FileChunk, FileEnd and FileCancel from the peer.
    public func handle(_ msg: FHChannelMessage) {
        guard !closed else { return }
        switch msg.kind {
        case .fileOffer(let o)?: offer(o)
        case .fileChunk(let c)?: chunk(c)
        case .fileEnd(let e)? where space.owns(e.id): confirmed(e)
        case .fileEnd(let e)?: end(e)
        case .fileCancel(let c)?: peerCancelled(c)
        default: break
        }
    }

    private func offer(_ o: FHFileOffer) {
        // The peer's ids are in its own space; a reused id would mix two files.
        guard !space.owns(o.id), o.id != 0, incoming[o.id] == nil else { return sendCancel(o.id, "Bad transfer id.") }
        let name = FileName.sanitize(o.name)
        if let why = refusal(o) { return sendCancel(o.id, why) }
        guard incoming.count < FileLimits.maxConcurrentIncoming else { return sendCancel(o.id, "Too many files at once.") }
        var item = Incoming(offer: o, name: name)
        switch o.purpose {
        case .clipboard:
            guard o.size <= FileLimits.maxClipboardBytes else { return sendCancel(o.id, "That clipboard item is too big.") }
            // Held in memory, so one at a time, and nothing is reserved from a size the
            // peer chose: memory grows only with data that actually arrived.
            guard !incoming.values.contains(where: { $0.memory != nil }) else { return sendCancel(o.id, "One clipboard item at a time.") }
            item.memory = Data()
        default:
            guard o.size <= FileLimits.maxFileBytes else { return sendCancel(o.id, "That file is too big.") }
            guard let dir = incomingDirectory() else { return sendCancel(o.id, "Files can't be received here.") }
            // Room for this file on top of what the files already being received still need:
            // several offers at once can't each count the same free space.
            if let free = freeSpace(dir), free < promisedBytes + o.size + FileLimits.freeSpaceMargin {
                return sendCancel(o.id, "Not enough free space.")
            }
            let part = dir.appendingPathComponent(".farhand-\(UUID().uuidString).part")
            guard FileManager.default.createFile(atPath: part.path, contents: nil),
                  let h = try? FileHandle(forWritingTo: part) else { return sendCancel(o.id, "Couldn't save the file.") }
            item.partURL = part
            item.handle = h
            item.directory = dir
        }
        incoming[o.id] = item
        report(o, name: name, done: 0, direction: .receiving, force: true)
    }

    /// Bytes the files being received have yet to write (each offer is at most 16 GiB and
    /// at most 8 run at once, so the sum can't overflow).
    private var promisedBytes: UInt64 {
        incoming.values.reduce(0) { $0 + ($1.memory == nil ? $1.offer.size - $1.received : 0) }
    }

    private func chunk(_ c: FHFileChunk) {
        guard var item = incoming[c.id] else { return }
        guard c.offset == item.received, item.received + UInt64(c.data.count) <= item.offer.size else {
            return abortIncoming(c.id, "The file arrived out of order.", notifyPeer: true)
        }
        if item.memory != nil {
            item.memory!.append(c.data)
        } else {
            do { try item.handle?.write(contentsOf: c.data) } catch { return abortIncoming(c.id, "Couldn't save the file (disk full?).", notifyPeer: true) }
        }
        item.hasher.update(data: c.data)
        item.received += UInt64(c.data.count)
        incoming[c.id] = item
        report(item.offer, name: item.name, done: item.received, direction: .receiving, force: false)
    }

    /// The receiver kept file `e.id`.
    private func confirmed(_ e: FHFileEnd) {
        guard let o = awaiting.removeValue(forKey: e.id) else { return }
        lastProgress[e.id] = nil
        events(.sent(name: o.name, index: Int(o.index), count: Int(o.count)))
    }

    private func end(_ e: FHFileEnd) {
        guard let item = incoming[e.id] else { return }
        guard item.received == item.offer.size, Data(item.hasher.finalize()) == e.sha256 else {
            return abortIncoming(e.id, "The file arrived damaged.", notifyPeer: true)
        }
        incoming[e.id] = nil
        lastProgress[e.id] = nil
        report(item.offer, name: item.name, done: item.received, direction: .receiving, force: true)
        if let data = item.memory {
            confirm(e)
            events(.receivedClipboard(data: data, mimeType: item.offer.mimeType))
            return
        }
        try? item.handle?.close()
        guard let part = item.partURL, let dir = item.directory else { return }
        let dest = FileName.unique(item.name, in: dir)
        do {
            try Self.quarantine(part)
            try FileManager.default.moveItem(at: part, to: dest)
            confirm(e)
            events(.receivedFile(url: dest, name: dest.lastPathComponent, index: Int(item.offer.index), count: Int(item.offer.count)))
        } catch {
            try? FileManager.default.removeItem(at: part)
            events(.failed(name: item.name, reason: "Couldn't save the file.", direction: .receiving, byPeer: false))
        }
    }

    private func peerCancelled(_ c: FHFileCancel) {
        let reason = ChannelValidator.truncateUTF16(c.reason, max: FileLimits.maxReasonUTF16)
        if c.id == 0 {
            events(.notice(reason.isEmpty ? "Nothing to send." : reason))
        } else if space.owns(c.id) {
            if current?.offer.id == c.id {
                cancelOutgoing(reason: reason.isEmpty ? "Cancelled on the other side." : reason, notifyPeer: false, byPeer: true)
                pump()
            } else if let o = awaiting.removeValue(forKey: c.id) {
                events(.failed(name: o.name, reason: reason.isEmpty ? "Not saved on the other side." : reason, direction: .sending, byPeer: true))
            } else if let i = queued.firstIndex(where: { $0.offer.id == c.id }) {
                let o = queued.remove(at: i)
                events(.failed(name: o.offer.name, reason: reason, direction: .sending, byPeer: true))
            }
        } else if incoming[c.id] != nil {
            abortIncoming(c.id, reason.isEmpty ? "Cancelled on the other side." : reason, notifyPeer: false, byPeer: true)
        }
    }

    private func abortIncoming(_ id: UInt32, _ reason: String, notifyPeer: Bool, byPeer: Bool = false) {
        guard let item = incoming.removeValue(forKey: id) else { return }
        lastProgress[id] = nil
        try? item.handle?.close()
        if let part = item.partURL { try? FileManager.default.removeItem(at: part) }
        if notifyPeer { sendCancel(id, reason) }
        events(.failed(name: item.name, reason: reason, direction: .receiving, byPeer: byPeer))
    }

    // MARK: both

    /// Stops everything in both directions and tells the peer (the user pressed Cancel).
    public func cancelAll(reason: String = "Cancelled.") {
        if let o = current { sendCancel(o.offer.id, reason) }
        cancelOutgoing(reason: reason, notifyPeer: false)
        for o in queued { events(.failed(name: o.offer.name, reason: reason, direction: .sending, byPeer: false)) }
        queued.removeAll()
        for id in Array(incoming.keys) { abortIncoming(id, reason, notifyPeer: true) }
    }

    /// The session ended: drops everything and deletes partial files, sends nothing.
    public func close() {
        guard !closed else { return }
        closed = true
        try? current?.handle?.close()
        current = nil
        queued.removeAll()
        awaiting.removeAll()
        for (_, item) in incoming {
            try? item.handle?.close()
            if let part = item.partURL { try? FileManager.default.removeItem(at: part) }
        }
        incoming.removeAll()
    }

    /// Tells the sender file `e.id` was kept (it echoes the digest).
    private func confirm(_ e: FHFileEnd) {
        var m = FHChannelMessage()
        m.fileEnd = e
        _ = sendMessage(m)
    }

    /// Answers a FileRequest that has nothing to send.
    public func notice(_ text: String) { sendCancel(0, text) }

    private func sendCancel(_ id: UInt32, _ reason: String) {
        var c = FHFileCancel()
        c.id = id
        c.reason = reason
        var m = FHChannelMessage()
        m.fileCancel = c
        _ = sendMessage(m)
    }

    private func report(_ o: FHFileOffer, name: String? = nil, done: UInt64, direction: FileTransferProgress.Direction, force: Bool) {
        let now = Date()
        if !force, let last = lastProgress[o.id], now.timeIntervalSince(last) < 0.2 { return }
        lastProgress[o.id] = now
        events(.progress(FileTransferProgress(id: o.id, name: name ?? o.name, size: o.size, done: done, direction: direction,
                                              index: Int(o.index), count: Int(o.count))))
    }
}
