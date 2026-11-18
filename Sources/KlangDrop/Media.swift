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

    /// Something to play: a file, or a track of a CUE image inside one.
    struct Entry: Sendable {
        let url: URL
        var segment: Segment?
        var cueTrack: CueSheet.Track?
        var cueAlbum = ""
        var cuePerformer = ""
    }

    /// What to play among dropped files and folders (folders are walked), without duplicates.
    /// A CUE image becomes its tracks instead of one long file.
    static func expand(_ urls: [URL]) -> [Entry] {
        var audio: [URL] = []
        var cues: [(cue: URL, only: URL?)] = []   // only: a dropped file, the CUE used just for it
        var seenAudio = Set<String>()
        var seenCue = Set<String>()
        func addAudio(_ u: URL) {
            if isAudio(u), seenAudio.insert(u.standardizedFileURL.path).inserted { audio.append(u.standardizedFileURL) }
        }
        func addCue(_ u: URL, only: URL? = nil) {
            if u.pathExtension.lowercased() == "cue", seenCue.insert(u.standardizedFileURL.path + (only?.path ?? "")).inserted {
                cues.append((u.standardizedFileURL, only))
            }
        }
        for u in urls {
            var dir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: u.path, isDirectory: &dir) else { continue }
            if dir.boolValue {
                let e = FileManager.default.enumerator(at: u, includingPropertiesForKeys: [.isRegularFileKey],
                                                       options: [.skipsHiddenFiles, .skipsPackageDescendants])
                while let f = e?.nextObject() as? URL { addAudio(f); addCue(f) }
            } else if u.pathExtension.lowercased() == "cue" {
                addCue(u)
            } else if isAudio(u) {
                addAudio(u)
                // A single image dropped without its CUE: the CUE next to it still splits it.
                let siblings = (try? FileManager.default.contentsOfDirectory(at: u.deletingLastPathComponent(), includingPropertiesForKeys: nil)) ?? []
                for c in siblings { addCue(c, only: u.standardizedFileURL) }
            }
        }
        var out: [Entry] = []
        var covered = Set<String>()
        var seen = Set<String>()
        for (cue, only) in cues {
            guard let sheet = CueSheet.read(cue) else { continue }
            for e in sheet.entries(near: cue) where only == nil || e.url.path == only!.path {
                covered.insert(e.url.path)
                guard seen.insert(e.url.path + e.segment.key).inserted else { continue }
                out.append(Entry(url: e.url, segment: e.segment, cueTrack: e.track, cueAlbum: sheet.title, cuePerformer: sheet.performer))
                if !seenAudio.contains(e.url.path) { seenAudio.insert(e.url.path) }
            }
        }
        for u in audio where !covered.contains(u.path) && seen.insert(u.path).inserted {
            out.append(Entry(url: u))
        }
        return out
    }

    /// A CUE track's info: the image's tags and length, the CUE's names and numbers.
    static func info(for e: Entry, file: TrackInfo) -> TrackInfo {
        guard let seg = e.segment, let t = e.cueTrack else { return file }
        var i = file
        i.title = t.title.isEmpty ? "Трек \(t.number)" : t.title
        let performer = t.performer.isEmpty ? e.cuePerformer : t.performer
        if !performer.isEmpty { i.artist = performer }
        if !e.cueAlbum.isEmpty { i.album = e.cueAlbum }
        i.number = t.number
        i.disc = nil
        i.duration = max(0, (seg.end ?? file.duration) - seg.start)
        return i
    }

    /// Album order: by folder, then disc and track number from the tags, then file name and
    /// position in the file (CUE tracks).
    static func ordered(_ files: [(url: URL, info: TrackInfo)]) -> [(url: URL, info: TrackInfo)] {
        files.sorted { before($0.url, $0.info, nil, $1.url, $1.info, nil) }
    }

    static func ordered(_ items: [Item]) -> [Item] {
        items.sorted { before($0.url, $0.info, $0.segment, $1.url, $1.info, $1.segment) }
    }

    private static func before(_ ua: URL, _ a: TrackInfo, _ sa: Segment?, _ ub: URL, _ b: TrackInfo, _ sb: Segment?) -> Bool {
        let fa = ua.deletingLastPathComponent().path, fb = ub.deletingLastPathComponent().path
        if fa != fb { return fa.localizedStandardCompare(fb) == .orderedAscending }
        if (a.disc ?? 1) != (b.disc ?? 1) { return (a.disc ?? 1) < (b.disc ?? 1) }
        if let na = a.number, let nb = b.number, na != nb { return na < nb }
        if ua.path != ub.path { return ua.lastPathComponent.localizedStandardCompare(ub.lastPathComponent) == .orderedAscending }
        return (sa?.start ?? 0) < (sb?.start ?? 0)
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

    // MARK: Covers from the internet

    /// "The Album (Remastered)" → "album": to compare names across services.
    static func key(_ s: String) -> String {
        var t = s.lowercased()
            .replacingOccurrences(of: #"[\(\[][^\)\]]*[\)\]]"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "&", with: "and")
        t = String(t.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init))
        for prefix in ["the", "a"] where t.hasPrefix(prefix) && t.count > prefix.count + 3 { t.removeFirst(prefix.count) }
        return t
    }

    /// A cover from iTunes or Deezer when the album has none, only if artist and title match exactly
    /// (a wrong picture is worse than none). Kept in the cache, so it's looked up once.
    static func onlineCover(artist: String, album: String) async -> URL? {
        guard !artist.isEmpty, !album.isEmpty else { return nil }
        let out = cacheDir.appendingPathComponent("cover-online-" + hash(key(artist) + "|" + key(album)) + ".jpg")
        let none = out.appendingPathExtension("none")
        if FileManager.default.fileExists(atPath: out.path) { return out }
        if FileManager.default.fileExists(atPath: none.path) { return nil }
        let title = album.replacingOccurrences(of: #"\s*[\(\[][^\)\]]*[\)\]]"#, with: "", options: .regularExpression)
        let term = artist + " " + title
        async let it = itunes(term)
        async let dz = deezer(term)
        let found = (await it) + (await dz)
        guard let hit = found.first(where: { key($0.artist) == key(artist) && key($0.album) == key(album) }),
              let (data, resp) = try? await URLSession.shared.data(from: hit.url),
              (resp as? HTTPURLResponse)?.statusCode == 200, data.count > 1000 else {
            // Found nothing that matches: don't ask again for this album (unless the network failed).
            if !found.isEmpty { FileManager.default.createFile(atPath: none.path, contents: nil) }
            return nil
        }
        try? data.write(to: out, options: .atomic)
        return FileManager.default.fileExists(atPath: out.path) ? out : nil
    }

    private struct Found { let artist: String; let album: String; let url: URL }

    private static func json(_ url: URL) async -> [String: Any]? {
        var r = URLRequest(url: url, timeoutInterval: 8)
        r.setValue("KlangDrop (https://github.com/satsura/klang-drop)", forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await URLSession.shared.data(for: r), (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    private static func itunes(_ term: String) async -> [Found] {
        var c = URLComponents(string: "https://itunes.apple.com/search")!
        c.queryItems = [.init(name: "term", value: term), .init(name: "entity", value: "album"), .init(name: "limit", value: "8")]
        let list = await json(c.url!)?["results"] as? [[String: Any]] ?? []
        return list.compactMap { a in
            guard let small = a["artworkUrl100"] as? String,
                  let url = URL(string: small.replacingOccurrences(of: "100x100bb", with: "1000x1000bb")) else { return nil }
            return Found(artist: a["artistName"] as? String ?? "", album: a["collectionName"] as? String ?? "", url: url)
        }
    }

    private static func deezer(_ term: String) async -> [Found] {
        var c = URLComponents(string: "https://api.deezer.com/search/album")!
        c.queryItems = [.init(name: "q", value: term), .init(name: "limit", value: "8")]
        let list = await json(c.url!)?["data"] as? [[String: Any]] ?? []
        return list.compactMap { a in
            guard let url = (a["cover_xl"] as? String).flatMap(URL.init(string:)) else { return nil }
            return Found(artist: (a["artist"] as? [String: Any])?["name"] as? String ?? "", album: a["title"] as? String ?? "", url: url)
        }
    }
}
