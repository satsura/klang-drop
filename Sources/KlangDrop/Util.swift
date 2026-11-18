import Foundation

enum DropError: LocalizedError {
    case speaker(String)
    case noSpeaker
    case noLocalIP
    case unplayable(String)

    var errorDescription: String? {
        switch self {
        case .speaker(let s): return "Колонка: \(s)"
        case .noSpeaker: return "Выбери колонку вверху окна"
        case .noLocalIP: return "Не нашёл адрес этого Mac в сети колонки"
        case .unplayable(let s): return "Не получилось подготовить файл: \(s)"
        }
    }
}

func xmlEscape(_ s: String) -> String {
    s.replacingOccurrences(of: "&", with: "&amp;")
        .replacingOccurrences(of: "<", with: "&lt;")
        .replacingOccurrences(of: ">", with: "&gt;")
        .replacingOccurrences(of: "\"", with: "&quot;")
        .replacingOccurrences(of: "'", with: "&apos;")
}

func xmlUnescape(_ s: String) -> String {
    s.replacingOccurrences(of: "&lt;", with: "<")
        .replacingOccurrences(of: "&gt;", with: ">")
        .replacingOccurrences(of: "&quot;", with: "\"")
        .replacingOccurrences(of: "&apos;", with: "'")
        .replacingOccurrences(of: "&amp;", with: "&")
}

func xmlValue(_ xml: String, _ tag: String) -> String? {
    guard let open = xml.range(of: "<\(tag)>"),
          let close = xml.range(of: "</\(tag)>", range: open.upperBound..<xml.endIndex) else { return nil }
    return String(xml[open.upperBound..<close.lowerBound])
}

func hms(_ seconds: Double) -> String {
    let s = max(0, Int(seconds.rounded(.down)))
    return String(format: "%d:%02d:%02d", s / 3600, (s / 60) % 60, s % 60)
}

func parseHMS(_ s: String) -> Double {
    let parts = s.split(separator: ":").map { Double($0) ?? 0 }
    return parts.reduce(0) { $0 * 60 + $1 }
}

func mmss(_ seconds: Double) -> String {
    let s = max(0, Int(seconds.rounded(.down)))
    if s >= 3600 { return String(format: "%d:%02d:%02d", s / 3600, (s / 60) % 60, s % 60) }
    return String(format: "%d:%02d", s / 60, s % 60)
}

/// IPv4 address of this Mac on the same subnet as `target`.
func localIP(toward target: String) -> String? {
    var ifaddr: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
    defer { freeifaddrs(ifaddr) }
    let t = inet_addr(target)
    var fallback: String?
    for p in sequence(first: first, next: { $0.pointee.ifa_next }) {
        let a = p.pointee
        guard let sa = a.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET), let nm = a.ifa_netmask,
              a.ifa_flags & UInt32(IFF_LOOPBACK) == 0, a.ifa_flags & UInt32(IFF_UP) != 0 else { continue }
        let ip = sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr.s_addr }
        let mask = nm.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr.s_addr }
        let s = String(cString: inet_ntoa(in_addr(s_addr: ip)))
        if ip & mask == t & mask { return s }
        if fallback == nil { fallback = s }
    }
    return fallback
}

/// Runs a tool and waits; true on exit code 0.
@discardableResult
func run(_ tool: String, _ args: [String]) async -> Bool {
    await withCheckedContinuation { cont in
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        p.terminationHandler = { cont.resume(returning: $0.terminationStatus == 0) }
        do { try p.run() } catch { cont.resume(returning: false) }
    }
}

/// Runs a tool and returns its standard output (nil on failure).
func output(_ tool: String, _ args: [String]) async -> Data? {
    await withCheckedContinuation { cont in
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        // waitUntilExit() needs a run loop and can hang on a dispatch thread: wait for the handler.
        let exited = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in exited.signal() }
        do { try p.run() } catch { cont.resume(returning: nil); return }
        DispatchQueue.global().async {
            let data = pipe.fileHandleForReading.readDataToEndOfFile()   // to the end, or a big output blocks the tool
            exited.wait()
            cont.resume(returning: p.terminationStatus == 0 ? data : nil)
        }
    }
}

/// ffmpeg / ffprobe from Homebrew, if installed: they read every format (OGG, Opus, APE, WMA…).
enum Tools {
    static func find(_ name: String) -> String? {
        ["/opt/homebrew/bin/\(name)", "/usr/local/bin/\(name)"].first { FileManager.default.isExecutableFile(atPath: $0) }
    }
    static let ffmpeg = find("ffmpeg")
    static let ffprobe = find("ffprobe")
}

/// Appends a line to ~/Library/Logs/KlangDrop.log.
func log(_ s: String) {
    guard NSClassFromString("XCTestCase") == nil else { return }
    let url = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0].appendingPathComponent("Logs/KlangDrop.log")
    let line = Data("\(Date()) \(s)\n".utf8)
    if let h = try? FileHandle(forWritingTo: url) {
        h.seekToEndOfFile(); h.write(line); try? h.close()
    } else {
        try? line.write(to: url)
    }
}
