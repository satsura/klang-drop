import AVFoundation
import CryptoKit
import Foundation

/// What a dropped file is: tags, length, codec.
struct TrackInfo: Equatable, Sendable {
    var title: String
    var artist = ""
    var album = ""
    var disc: Int?
    var number: Int?
    var duration: Double = 0
    /// "flac", "mp3", "aac", "alac", "vorbis"… (ffprobe's names); the extension without ffprobe.
    var codec = ""
    var sampleRate: Int?
}

enum Media {
    static let audioExtensions: Set<String> = [
        "mp3", "m4a", "m4b", "mp4", "aac", "flac", "wav", "aif", "aiff", "aifc", "caf", "alac",
        "ogg", "oga", "opus", "wma", "ape", "wv", "mka", "dsf", "dff", "tta",
    ]

    static func isAudio(_ url: URL) -> Bool { audioExtensions.contains(url.pathExtension.lowercased()) }

    /// Audio files among dropped files and folders (folders are walked), without duplicates.
    static func expand(_ urls: [URL]) -> [URL] {
        var out: [URL] = []
        var seen = Set<String>()
        func add(_ u: URL) {
            if isAudio(u), seen.insert(u.standardizedFileURL.path).inserted { out.append(u.standardizedFileURL) }
        }
        for u in urls {
            var dir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: u.path, isDirectory: &dir) else { continue }
            if dir.boolValue {
                let e = FileManager.default.enumerator(at: u, includingPropertiesForKeys: [.isRegularFileKey],
                                                       options: [.skipsHiddenFiles, .skipsPackageDescendants])
                while let f = e?.nextObject() as? URL { add(f) }
            } else {
                add(u)
            }
        }
        return out
    }

    /// Album order: by folder, then disc and track number from the tags, then file name.
    static func ordered(_ files: [(url: URL, info: TrackInfo)]) -> [(url: URL, info: TrackInfo)] {
        files.sorted { a, b in
            let fa = a.url.deletingLastPathComponent().path, fb = b.url.deletingLastPathComponent().path
            if fa != fb { return fa.localizedStandardCompare(fb) == .orderedAscending }
            if (a.info.disc ?? 1) != (b.info.disc ?? 1) { return (a.info.disc ?? 1) < (b.info.disc ?? 1) }
            if let na = a.info.number, let nb = b.info.number, na != nb { return na < nb }
            return a.url.lastPathComponent.localizedStandardCompare(b.url.lastPathComponent) == .orderedAscending
        }
    }

    /// A title from a file name: "03 - Song.flac", "03. Song", "1-03 Song" → "Song".
    static func title(fromFileName name: String) -> String {
        let base = (name as NSString).deletingPathExtension
        let stripped = base.replacingOccurrences(of: #"^\s*(\d{1,2}[-.])?\d{1,3}\s*([-–.)_]\s*|\s+)"#, with: "", options: .regularExpression)
        return stripped.isEmpty ? base : stripped
    }

    /// "3/12" → 3.
    static func leadingNumber(_ s: String?) -> Int? {
        guard let s else { return nil }
        return Int(s.split(separator: "/").first?.trimmingCharacters(in: .whitespaces) ?? "")
    }

    static func probe(_ url: URL) async -> TrackInfo {
        if let ffprobe = Tools.ffprobe,
           let data = await output(ffprobe, ["-v", "quiet", "-print_format", "json", "-show_format", "-show_streams",
                                             "-select_streams", "a:0", url.path]),
           let info = parse(ffprobe: data, fileName: url.lastPathComponent) {
            return info
        }
        return await probeAVFoundation(url)
    }

    /// ffprobe's JSON → TrackInfo. Tag names differ in case between formats.
    static func parse(ffprobe data: Data, fileName: String) -> TrackInfo? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let format = json["format"] as? [String: Any] ?? [:]
        let stream = (json["streams"] as? [[String: Any]])?.first ?? [:]
        var tags: [String: String] = [:]
        for source in [stream["tags"], format["tags"]] {
            for (k, v) in source as? [String: Any] ?? [:] { tags[k.lowercased()] = "\(v)" }
        }
        func tag(_ keys: String...) -> String? {
            keys.lazy.compactMap { tags[$0]?.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty }
        }
        guard !stream.isEmpty else { return nil }
        var info = TrackInfo(title: tag("title") ?? title(fromFileName: fileName))
        info.artist = tag("artist", "album_artist", "albumartist") ?? ""
        info.album = tag("album") ?? ""
        info.number = leadingNumber(tag("track", "tracknumber"))
        info.disc = leadingNumber(tag("disc", "discnumber"))
        info.duration = Double(format["duration"] as? String ?? "") ?? Double(stream["duration"] as? String ?? "") ?? 0
        info.codec = (stream["codec_name"] as? String ?? "").lowercased()
        info.sampleRate = Int(stream["sample_rate"] as? String ?? "")
        return info
    }

    private static func probeAVFoundation(_ url: URL) async -> TrackInfo {
        var info = TrackInfo(title: title(fromFileName: url.lastPathComponent))
        info.codec = url.pathExtension.lowercased() == "m4a" ? "aac" : url.pathExtension.lowercased()
        let asset = AVURLAsset(url: url)
        if let d = try? await asset.load(.duration), d.isNumeric { info.duration = d.seconds }
        if let items = try? await asset.load(.commonMetadata) {
            for item in items {
                guard let value = try? await item.load(.stringValue), !value.isEmpty else { continue }
                switch item.commonKey {
                case .commonKeyTitle?: info.title = value
                case .commonKeyArtist?: info.artist = value
                case .commonKeyAlbumName?: info.album = value
                default: break
                }
            }
        }
        if let f = try? AVAudioFile(forReading: url) { info.sampleRate = Int(f.fileFormat.sampleRate) }
        return info
    }

    // MARK: Cover

    static let cacheDir: URL = {
        let d = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("KlangDrop", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    static func hash(_ s: String) -> String {
        SHA256.hash(data: Data(s.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    /// The album picture: an image next to the file (cover.jpg, folder.jpg…), or the one inside it.
    static func cover(for url: URL, album: String) async -> URL? {
        let dir = url.deletingLastPathComponent()
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        for stem in ["cover", "folder", "front", "albumart", "album"] {
            if let n = names.first(where: { n in
                let l = n.lowercased()
                return ["jpg", "jpeg", "png"].contains((l as NSString).pathExtension) && (l as NSString).deletingPathExtension == stem
            }) { return dir.appendingPathComponent(n) }
        }
        let out = cacheDir.appendingPathComponent("cover-" + hash(dir.path + "|" + album) + ".jpg")
        if FileManager.default.fileExists(atPath: out.path) { return out }
        if let ffmpeg = Tools.ffmpeg {
            let ok = await run(ffmpeg, ["-v", "quiet", "-y", "-i", url.path, "-an", "-frames:v", "1",
                                        "-vf", "scale='min(800,iw)':-2", out.path])
            if ok, FileManager.default.fileExists(atPath: out.path) { return out }
        }
        // Without ffmpeg: AVFoundation finds artwork in MP3 and M4A files.
        if let items = try? await AVURLAsset(url: url).load(.commonMetadata),
           let art = items.first(where: { $0.commonKey == .commonKeyArtwork }),
           let data = try? await art.load(.dataValue), (try? data.write(to: out)) != nil {
            return out
        }
        return nil
    }
}
