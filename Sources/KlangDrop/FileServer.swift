import Foundation
import Network

/// Minimal HTTP server with Range support: hands the prepared files to the speaker.
/// Only files registered with `publish` are served.
final class FileServer: @unchecked Sendable {
    static let shared = FileServer()

    private let q = DispatchQueue(label: "klangdrop.fileserver")
    private var listener: NWListener?
    private var files: [String: (url: URL, mime: String, growing: (@Sendable () -> Bool)?)] = [:]
    private(set) var port: UInt16 = 0
    /// A fixed port, so a speaker that still holds our address after a restart can fetch it.
    /// Not KlangPlayer's 47830: both apps can run at once.
    private let fixedPort: NWEndpoint.Port?

    init(port: UInt16? = 47840) {
        fixedPort = port.flatMap { NWEndpoint.Port(rawValue: $0) }
    }

    func start() {
        guard listener == nil else { return }
        for attempt in 0..<6 {
            listen(on: fixedPort, fallback: attempt == 5)
            if listener != nil || fixedPort == nil { return }
            Thread.sleep(forTimeInterval: 0.3)
        }
    }

    private func listen(on port: NWEndpoint.Port?, fallback: Bool) {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        let l: NWListener?
        if let port { l = try? NWListener(using: params, on: port) } else { l = try? NWListener(using: params) }
        guard let l else {
            if port != nil, fallback { listen(on: nil, fallback: false) }
            return
        }
        let sem = DispatchSemaphore(value: 0)
        l.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                self?.port = l.port?.rawValue ?? 0
                sem.signal()
            case .failed(let e):
                log("fileserver failed: \(e)")
                l.cancel()
                sem.signal()
                // It was running (e.g. the network went away during sleep): listen again.
                DispatchQueue.main.async {
                    guard let self, self.listener === l else { return }
                    self.listener = nil
                    self.port = 0
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.start() }
                }
            default:
                break
            }
        }
        l.newConnectionHandler = { [weak self] c in self?.handle(c) }
        l.start(queue: q)
        listener = l
        _ = sem.wait(timeout: .now() + 3)
        if self.port == 0 {
            listener = nil
            if port != nil, fallback { listen(on: nil, fallback: false) }
        }
    }

    /// Registers a file under `path` ("/f/<id>.m4a").
    func publish(_ url: URL, mime: String, at path: String) {
        q.sync { files[path] = (url, mime, nil) }
    }

    /// A file that is still being written (a live stream): sent as it grows while `growing` says
    /// so, then served like any other file (with ranges, so the speaker can seek in it).
    func publishGrowing(_ url: URL, mime: String, at path: String, growing: @escaping @Sendable () -> Bool) {
        q.sync { files[path] = (url, mime, growing) }
    }

    func unpublish(_ path: String) {
        q.sync { _ = files.removeValue(forKey: path) }
    }

    private func handle(_ c: NWConnection) {
        c.start(queue: q)
        readHeader(c, Data())
    }

    private func readHeader(_ c: NWConnection, _ buf: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, done, err in
            guard let self else { return }
            var buf = buf
            if let data { buf.append(data) }
            if let end = buf.range(of: Data("\r\n\r\n".utf8)) {
                self.respond(c, String(decoding: buf[..<end.lowerBound], as: UTF8.self))
            } else if done || err != nil || buf.count > 65_536 {
                c.cancel()
            } else {
                self.readHeader(c, buf)
            }
        }
    }

    /// Parses "bytes=a-b" / "bytes=a-" / "bytes=-n" against a file of `size` bytes.
    static func range(_ header: String?, size: Int64) -> (start: Int64, end: Int64, partial: Bool) {
        guard let r = header, r.hasPrefix("bytes=") else { return (0, size - 1, false) }
        let spec = r.dropFirst(6).split(separator: ",").first.map(String.init) ?? ""
        let p = spec.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        guard p.count == 2 else { return (0, size - 1, false) }
        if p[0].isEmpty, let n = Int64(p[1]) { return (max(0, size - n), size - 1, true) }
        let start = Int64(p[0]) ?? 0
        let end = Int64(p[1]).map { min($0, size - 1) } ?? size - 1
        return (start, end, true)
    }

    private func respond(_ c: NWConnection, _ head: String) {
        let lines = head.components(separatedBy: "\r\n")
        let req = lines.first?.split(separator: " ") ?? []
        guard req.count >= 2 else { c.cancel(); return }
        let method = String(req[0])
        let path = String(req[1].split(separator: "?").first ?? "")
        var headers: [String: String] = [:]
        for l in lines.dropFirst() {
            if let i = l.firstIndex(of: ":") {
                headers[l[..<i].lowercased()] = l[l.index(after: i)...].trimmingCharacters(in: .whitespaces)
            }
        }
        if method == "GET" || method == "HEAD", let entry = files[path], let growing = entry.growing, growing(),
           let fh = try? FileHandle(forReadingFrom: entry.url) {
            // Still being written: no length, no ranges; the bytes follow as they come.
            var h = "HTTP/1.1 200 OK\r\nContent-Type: \(entry.mime)\r\n"
            h += "transferMode.dlna.org: Streaming\r\n"
            h += "contentFeatures.dlna.org: DLNA.ORG_OP=00;DLNA.ORG_CI=0;DLNA.ORG_FLAGS=01700000000000000000000000000000\r\n"
            h += "Connection: close\r\n\r\n"
            if method == "HEAD" { try? fh.close(); send(c, h); return }
            c.send(content: Data(h.utf8), completion: .contentProcessed { [weak self] err in
                guard err == nil else { try? fh.close(); c.cancel(); return }
                self?.streamGrowing(c, fh, growing)
            })
            return
        }
        guard method == "GET" || method == "HEAD",
              let entry = files[path],
              let attrs = try? FileManager.default.attributesOfItem(atPath: entry.url.path),
              let size = (attrs[.size] as? NSNumber)?.int64Value, size > 0,
              let fh = try? FileHandle(forReadingFrom: entry.url)
        else {
            send(c, "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
            return
        }
        let (start, end, partial) = Self.range(headers["range"], size: size)
        guard start <= end else {
            try? fh.close()
            send(c, "HTTP/1.1 416 Range Not Satisfiable\r\nContent-Range: bytes */\(size)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
            return
        }
        var h = partial ? "HTTP/1.1 206 Partial Content\r\n" : "HTTP/1.1 200 OK\r\n"
        h += "Content-Type: \(entry.mime)\r\n"
        h += "Content-Length: \(end - start + 1)\r\n"
        h += "Accept-Ranges: bytes\r\n"
        if partial { h += "Content-Range: bytes \(start)-\(end)/\(size)\r\n" }
        if entry.mime.hasPrefix("audio/") {
            h += "transferMode.dlna.org: Streaming\r\n"
            h += "contentFeatures.dlna.org: DLNA.ORG_OP=01;DLNA.ORG_CI=0;DLNA.ORG_FLAGS=01700000000000000000000000000000\r\n"
        }
        h += "Connection: close\r\n\r\n"

        if method == "HEAD" {
            try? fh.close()
            send(c, h)
            return
        }
        c.send(content: Data(h.utf8), completion: .contentProcessed { [weak self] err in
            guard err == nil else { try? fh.close(); c.cancel(); return }
            try? fh.seek(toOffset: UInt64(start))
            self?.stream(c, fh, remaining: end - start + 1)
        })
    }

    private func stream(_ c: NWConnection, _ fh: FileHandle, remaining: Int64) {
        guard remaining > 0, let chunk = try? fh.read(upToCount: Int(min(262_144, remaining))), !chunk.isEmpty else {
            try? fh.close()
            c.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in c.cancel() })
            return
        }
        c.send(content: chunk, completion: .contentProcessed { [weak self] err in
            guard err == nil else { try? fh.close(); c.cancel(); return }
            self?.stream(c, fh, remaining: remaining - Int64(chunk.count))
        })
    }

    private func streamGrowing(_ c: NWConnection, _ fh: FileHandle, _ growing: @escaping @Sendable () -> Bool) {
        let chunk = (try? fh.read(upToCount: 65_536)) ?? Data()
        if chunk.isEmpty {
            if growing() {
                q.asyncAfter(deadline: .now() + 0.03) { [weak self] in self?.streamGrowing(c, fh, growing) }
            } else if let rest = try? fh.readToEnd(), !rest.isEmpty {
                c.send(content: rest, completion: .contentProcessed { [weak self] _ in self?.streamGrowing(c, fh, growing) })
            } else {
                try? fh.close()
                c.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in c.cancel() })
            }
            return
        }
        c.send(content: chunk, completion: .contentProcessed { [weak self] err in
            guard err == nil else { try? fh.close(); c.cancel(); return }
            self?.streamGrowing(c, fh, growing)
        })
    }

    private func send(_ c: NWConnection, _ s: String) {
        c.send(content: Data(s.utf8), contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in c.cancel() })
    }
}
