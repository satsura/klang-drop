import AVFoundation
import Foundation

/// What the speaker gets for a file.
struct Prepared: Equatable, Sendable {
    let file: URL
    let mime: String
}

/// An MP3 stream of a file being written right now by ffmpeg.
final class LiveFile: @unchecked Sendable {
    let file: URL
    private let process: Process
    init(file: URL, process: Process) { self.file = file; self.process = process }
    var running: Bool { process.isRunning }
    func stop() { if process.isRunning { process.terminate() } }
}

/// Holds copies from the network while a live stream starts: it reads the same network and
/// must get its first data to the speaker at once.
final class CopyGate: @unchecked Sendable {
    static let shared = CopyGate()
    private let lock = NSLock()
    private var until = Date.distantPast

    func hold(for seconds: Double) { lock.lock(); until = Date().addingTimeInterval(seconds); lock.unlock() }
    func open() { lock.lock(); until = .distantPast; lock.unlock() }
    var held: Bool { lock.lock(); defer { lock.unlock() }; return Date() < until }
}

/// Turns a file into something the speaker plays.
/// - What the speaker plays itself (MP3, AAC; FLAC on a FLAC speaker) goes as it is, untouched.
/// - Everything else: AAC 320 (speakers without FLAC) or FLAC (lossless speakers), in a cache.
///   AAC is levelled to the same loudness first (EBU R128), one gain per album so its quiet
///   and loud songs stay as made.
/// - A track that has to start this second and isn't ready: a live MP3 320 stream (`live`).
actor Converter {
    static let shared = Converter()
    /// How far a conversion is, 0…1.
    typealias Progress = @Sendable (Double) -> Void

    enum Target: String { case aac, flac }

    private var running: [String: Task<Prepared, Error>] = [:]
    /// Source path → its loudness.
    private var measured: [String: Loudness.Result] = [:]
    /// Album → loudness of its measured tracks (LUFS), for one gain per album.
    private var albums: [String: [String: Double]] = [:]

    /// A file on a network share (the NAS): read once, in order, and not by many tasks at a time.
    nonisolated static func isNetwork(_ u: URL) -> Bool {
        (try? u.resourceValues(forKeys: [.volumeIsLocalKey]))?.volumeIsLocal == false
    }

    // Copies from the network: one at a time, in queue order. The network is the limit, so
    // parallel copies only share it and the track that's needed first gets ready later.
    private var copying = 0
    /// Lower `order` goes first (the next track before the ones after it).
    private var waiting: [(order: Int, go: CheckedContinuation<Void, Never>)] = []

    private func acquire(_ order: Int) async {
        if copying < 1 { copying += 1; return }
        await withCheckedContinuation { waiting.append((order, $0)) }   // the slot is handed over on release
    }

    private func release() {
        guard let i = waiting.indices.min(by: { waiting[$0].order < waiting[$1].order }) else { copying -= 1; return }
        waiting.remove(at: i).go.resume()
    }

    /// A local copy of a file on the network, with progress.
    private func stage(_ src: URL, into dir: URL, order: Int, progress: @escaping (Double) -> Void) async throws -> URL {
        await acquire(order)
        defer { release() }
        log("copy \(order): \(src.lastPathComponent)")
        let out = dir.appendingPathComponent("source." + src.pathExtension)
        try await Task.detached(priority: .userInitiated) {
            let total = Double((try? src.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
            guard let r = try? FileHandle(forReadingFrom: src) else { throw DropError.unplayable(src.lastPathComponent) }
            defer { try? r.close() }
            FileManager.default.createFile(atPath: out.path, contents: nil)
            let w = try FileHandle(forWritingTo: out)
            defer { try? w.close() }
            var done = 0.0
            while true {
                while CopyGate.shared.held { try await Task.sleep(nanoseconds: 100_000_000) }
                guard let chunk = try r.read(upToCount: 1 << 20), !chunk.isEmpty else { break }
                try w.write(contentsOf: chunk)
                done += Double(chunk.count)
                if total > 0 { progress(done / total) }
            }
        }.value
        return out
    }

    /// Runs a tool while reporting how big its output has grown against the size expected.
    private static func run(_ tool: String, _ args: [String], watching file: URL, expected: Double,
                            progress: @escaping (Double) -> Void) async -> Bool {
        let poll = Task.detached {
            while !Task.isCancelled {
                let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.doubleValue ?? 0
                if expected > 0 { progress(min(0.99, size / expected)) }
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
        }
        let ok = await KlangDrop.run(tool, args)
        poll.cancel()
        progress(1)
        return ok
    }

    /// Maps 0…1 of one step onto its share of the whole.
    private static func step(_ p: Progress?, _ from: Double, _ to: Double) -> (Double) -> Void {
        { f in p?(from + (to - from) * min(max(f, 0), 1)) }
    }

    /// The speaker's MIME type for a codec it can take as it is; nil if the file must be converted.
    static func nativeMime(codec: String, ext: String, sinks: [String]) -> String? {
        let e = ext.lowercased()
        switch codec {
        case "mp3" where sinks.contains("audio/mpeg"):
            return "audio/mpeg"
        case "aac" where ["m4a", "mp4", "m4b"].contains(e) && sinks.contains("audio/mp4"):
            return "audio/mp4"
        case "flac" where e == "flac":
            return sinks.first { $0 == "audio/flac" || $0 == "audio/x-flac" }
        default:
            return nil
        }
    }

    static func target(for sinks: [String]) -> Target {
        (sinks.contains("audio/flac") || sinks.contains("audio/x-flac")) && Tools.ffmpeg != nil ? .flac : .aac
    }

    /// ffmpeg input options for a part of a file (before -i).
    static func cut(_ seg: Segment?) -> [String] {
        guard let seg else { return [] }
        var a = ["-ss", String(format: "%.3f", seg.start)]
        if let end = seg.end { a += ["-t", String(format: "%.3f", end - seg.start)] }
        return a
    }

    /// Cache file for a source: changes when the file, the part, the target or levelling changes.
    static func cacheFile(for src: URL, segment: Segment? = nil, target: Target, level: Bool) -> URL {
        let a = try? FileManager.default.attributesOfItem(atPath: src.path)
        let size = (a?[.size] as? NSNumber)?.int64Value ?? 0
        let mtime = (a?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let key = Media.hash("\(src.path)\(segment?.key ?? "")|\(size)|\(mtime)|\(target.rawValue)|\(level && target == .aac)")
        return Media.cacheDir.appendingPathComponent(key + (target == .aac ? ".m4a" : ".flac"))
    }

    private static func mime(_ target: Target, _ sinks: [String]) -> String {
        target == .aac ? "audio/mp4" : (sinks.first { $0 == "audio/flac" || $0 == "audio/x-flac" } ?? "audio/flac")
    }

    /// Ready without any work: played as it is, or converted before.
    nonisolated func ready(_ src: URL, segment: Segment? = nil, info: TrackInfo, sinks: [String], level: Bool) -> Prepared? {
        if segment == nil, let mime = Self.nativeMime(codec: info.codec, ext: src.pathExtension, sinks: sinks) { return Prepared(file: src, mime: mime) }
        let t = Self.target(for: sinks)
        let out = Self.cacheFile(for: src, segment: segment, target: t, level: level)
        return FileManager.default.fileExists(atPath: out.path) ? Prepared(file: out, mime: Self.mime(t, sinks)) : nil
    }

    /// `order`: the place in the line for copies from the network.
    func prepare(_ src: URL, segment: Segment? = nil, info: TrackInfo, albumKey: String, sinks: [String], level: Bool,
                 order: Int = 0, progress: Progress? = nil) async throws -> Prepared {
        if let p = ready(src, segment: segment, info: info, sinks: sinks, level: level) { return p }
        let target = Self.target(for: sinks)
        let out = Self.cacheFile(for: src, segment: segment, target: target, level: level)
        let mime = Self.mime(target, sinks)
        if let t = running[out.path] { return try await t.value }
        let task = Task { () throws -> Prepared in
            switch target {
            case .flac: try await self.toFLAC(src, segment, out, info: info, order: order, progress: progress)
            case .aac: try await self.toAAC(src, segment, out, info: info, albumKey: albumKey, level: level, order: order, progress: progress)
            }
            return Prepared(file: out, mime: mime)
        }
        running[out.path] = task
        defer { running[out.path] = nil }
        return try await task.value
    }

    // MARK: Loudness

    /// Measures a track's loudness once (any format Core Audio reads) and files it under its album.
    /// A part of a file is measured from its decoded copy only.
    @discardableResult
    func measure(_ src: URL, segment: Segment? = nil, albumKey: String, decoded: URL? = nil) async -> Loudness.Result? {
        let key = src.path + (segment?.key ?? "")
        if let r = measured[key] { return r }
        guard segment == nil || decoded != nil else { return nil }
        let file = decoded ?? src
        guard let r = try? await Task.detached(priority: .userInitiated, operation: { try Loudness.measure(file) }).value else { return nil }
        measured[key] = r
        albums[albumKey, default: [:]][key] = r.lufs
        return r
    }

    /// The gain for a track: to bring its album (as measured so far) to the target.
    private func gain(_ r: Loudness.Result, albumKey: String) -> Double {
        Loudness.gain(toReach: Loudness.combined(Array((albums[albumKey] ?? [:]).values)), peak: r.peak)
    }

    // MARK: Conversion

    private func toFLAC(_ src: URL, _ seg: Segment?, _ out: URL, info: TrackInfo, order: Int, progress: Progress?) async throws {
        guard let ffmpeg = Tools.ffmpeg else { throw DropError.unplayable("нет ffmpeg") }
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("klangdrop-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }
        var input = src
        var p0 = 0.0
        if Self.isNetwork(src) {
            input = try await stage(src, into: tmp, order: order, progress: Self.step(progress, 0, 0.5))
            p0 = 0.5
        }
        let part = tmp.appendingPathComponent("out.flac")
        let expected = info.duration * Double(info.sampleRate ?? 44_100) * 2 * 2 * 0.6
        guard await Self.run(ffmpeg, ["-v", "error", "-y"] + Self.cut(seg) + ["-i", input.path, "-map", "0:a:0", "-c:a", "flac", part.path],
                             watching: part, expected: expected, progress: Self.step(progress, p0, 1)) else {
            throw DropError.unplayable(src.lastPathComponent)
        }
        try? fm.removeItem(at: out)
        try fm.moveItem(at: part, to: out)
    }

    private func toAAC(_ src: URL, _ seg: Segment?, _ out: URL, info: TrackInfo, albumKey: String, level: Bool,
                       order: Int, progress: Progress?) async throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("klangdrop-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }

        // From the network: a local copy first (the bulk of the wait), then everything is local.
        var source = src
        var p0 = 0.0
        if Self.isNetwork(src) {
            source = try await stage(src, into: tmp, order: order, progress: Self.step(progress, 0, 0.45))
            p0 = 0.45
        }
        let sr = Double(info.sampleRate ?? 44_100)
        // Core Audio reads FLAC, WAV, AIFF, ALAC, MP3, AAC; anything else (and a part of a file)
        // is decoded by ffmpeg first.
        var input = source
        if seg != nil || (try? AVAudioFile(forReading: source)) == nil {
            guard let ffmpeg = Tools.ffmpeg else { throw DropError.unplayable("\(src.lastPathComponent): нужен ffmpeg (brew install ffmpeg)") }
            let wav = tmp.appendingPathComponent("decoded.wav")
            let p1 = p0 + (1 - p0) * 0.25
            guard await Self.run(ffmpeg, ["-v", "error", "-y"] + Self.cut(seg) + ["-i", source.path, "-map", "0:a:0", "-c:a", "pcm_f32le", wav.path],
                                 watching: wav, expected: info.duration * sr * 2 * 4, progress: Self.step(progress, p0, p1)) else {
                throw DropError.unplayable(src.lastPathComponent)
            }
            input = wav
            p0 = p1
        }

        if level, let r = await measure(src, segment: seg, albumKey: albumKey, decoded: input == src ? nil : input) {
            progress?(p0 + (1 - p0) * 0.1)
            let g = gain(r, albumKey: albumKey)
            let leveled = tmp.appendingPathComponent("leveled.wav")
            let from = input
            if abs(g) >= 0.5,
               (try? await Task.detached(priority: .userInitiated, operation: { try Loudness.apply(g, from: from, to: leveled) }).value) != nil {
                log(String(format: "level %@: %.1f LUFS, gain %+.1f dB", src.lastPathComponent, r.lufs, g))
                input = leveled
            }
            p0 += (1 - p0) * 0.2
            progress?(p0)
        }

        // AAC takes up to 48 kHz.
        var format = "aac"
        let rate = info.sampleRate ?? (try? AVAudioFile(forReading: input)).map { Int($0.fileFormat.sampleRate) } ?? 44_100
        if rate > 48_000 { format = "aac@\(rate % 44_100 == 0 ? 44_100 : 48_000)" }
        let part = tmp.appendingPathComponent("out.m4a")
        guard await Self.run("/usr/bin/afconvert", ["-f", "m4af", "-d", format, "-b", "320000", "-q", "127", "-s", "0",
                                                    input.path, part.path],
                             watching: part, expected: info.duration * 40_000, progress: Self.step(progress, p0, 1)),
              fm.fileExists(atPath: part.path) else {
            throw DropError.unplayable(src.lastPathComponent)
        }
        try? fm.removeItem(at: out)
        try fm.moveItem(at: part, to: out)
    }

    // MARK: Live

    /// Starts an MP3 320 stream of the file at once: ffmpeg writes it into a file that is sent
    /// to the speaker as it grows (a 5-minute track is written whole in about a second and a half).
    func live(_ src: URL, segment: Segment? = nil, albumKey: String, level: Bool, sampleRate: Int?) async -> LiveFile? {
        guard let ffmpeg = Tools.ffmpeg else { return nil }
        var filter: [String] = []
        if level {
            // Measured before (the whole track): its album gain. Else a quick estimate from the start
            // of the track, so the start doesn't wait for the whole file, with a limiter in case the
            // rest has higher peaks.
            let key = src.path + (segment?.key ?? "")
            var r = measured[key]
            var estimate = false
            if r == nil, segment == nil {
                // From the NAS (~14 MB/s over Wi-Fi, 150 MB a hi-res track) only the first seconds.
                let seconds: Double = Self.isNetwork(src) ? 12 : 45
                r = try? await Task.detached(priority: .userInitiated) { try Loudness.measure(src, seconds: seconds) }.value
                estimate = true
            }
            if let r {
                let g = estimate ? Loudness.gain(toReach: r.lufs, peak: r.peak) : gain(r, albumKey: albumKey)
                if abs(g) >= 0.5 {
                    filter = ["-af", String(format: "volume=%.2fdB", g) + (estimate ? ",alimiter=limit=0.89:level=false" : "")]
                }
            }
        }
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("klangdrop-live-\(UUID().uuidString).mp3")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: ffmpeg)
        p.arguments = ["-v", "error", "-y"] + Self.cut(segment) + ["-i", src.path, "-map", "0:a:0"] + filter +
            ["-c:a", "libmp3lame", "-b:a", "320k", "-ar", (sampleRate ?? 44_100) % 44_100 == 0 ? "44100" : "48000",
             "-write_xing", "0", "-id3v2_version", "0", "-f", "mp3", out.path]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        FileManager.default.createFile(atPath: out.path, contents: nil)
        do { try p.run() } catch { return nil }
        return LiveFile(file: out, process: p)
    }

    /// Converted files not used for a month are removed.
    static func cleanCache(olderThan days: Double = 30) {
        let fm = FileManager.default
        let limit = Date().addingTimeInterval(-days * 86_400)
        for f in (try? fm.contentsOfDirectory(at: Media.cacheDir, includingPropertiesForKeys: [.contentAccessDateKey])) ?? [] {
            let used = (try? f.resourceValues(forKeys: [.contentAccessDateKey]))?.contentAccessDate ?? .distantPast
            if used < limit { try? fm.removeItem(at: f) }
        }
        // Live streams and work folders left from earlier runs (quit in the middle of a conversion).
        let hourAgo = Date().addingTimeInterval(-3600)
        for f in (try? fm.contentsOfDirectory(at: fm.temporaryDirectory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        where f.lastPathComponent.hasPrefix("klangdrop-") {
            let changed = (try? f.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            if f.lastPathComponent.hasPrefix("klangdrop-live-") || changed < hourAgo { try? fm.removeItem(at: f) }
        }
    }
}
