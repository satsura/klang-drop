import Foundation

/// A part of a file: a track of a CUE image ("album.flac" + "album.cue").
struct Segment: Hashable, Sendable {
    let start: Double
    /// nil: to the end of the file.
    let end: Double?
    var key: String { String(format: "#%.3f-%.3f", start, end ?? -1) }
}

/// CUE sheet: one audio file (or several) split into tracks.
struct CueSheet: Equatable {
    struct Track: Equatable {
        var number: Int
        var title = ""
        var performer = ""
        var file: String
        var start: Double = 0
    }
    var title = ""
    var performer = ""
    var tracks: [Track] = []

    /// UTF-8 (with or without BOM), else Windows-1251 (Russian rips), else Latin-1.
    static func read(_ url: URL) -> CueSheet? {
        guard let data = try? Data(contentsOf: url), data.count < 1_000_000 else { return nil }
        let cp1251 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.windowsCyrillic.rawValue)))
        let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: cp1251) ?? String(decoding: data, as: UTF8.self)
        return parse(text)
    }

    static func parse(_ text: String) -> CueSheet? {
        var sheet = CueSheet()
        var file: String?
        var current: Track?
        func quoted(_ rest: Substring) -> String {
            let s = rest.trimmingCharacters(in: .whitespaces)
            if s.hasPrefix("\""), let close = s.dropFirst().firstIndex(of: "\"") { return String(s[s.index(after: s.startIndex)..<close]) }
            return s
        }
        for raw in text.replacingOccurrences(of: "\u{FEFF}", with: "").components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard let space = line.firstIndex(of: " ") else { continue }
            let cmd = line[..<space].uppercased()
            let rest = line[line.index(after: space)...]
            switch cmd {
            case "FILE":
                // FILE "name.flac" WAVE: the name may contain spaces, the type comes last.
                let s = rest.trimmingCharacters(in: .whitespaces)
                if s.hasPrefix("\"") { file = quoted(rest) } else { file = s.split(separator: " ").dropLast().joined(separator: " ") }
            case "TRACK":
                if let t = current { sheet.tracks.append(t) }
                let n = Int(rest.split(separator: " ").first ?? "") ?? sheet.tracks.count + 1
                current = file.map { Track(number: n, file: $0) }
            case "TITLE":
                if current != nil { current?.title = quoted(rest) } else { sheet.title = quoted(rest) }
            case "PERFORMER":
                if current != nil { current?.performer = quoted(rest) } else { sheet.performer = quoted(rest) }
            case "INDEX":
                let parts = rest.split(separator: " ")
                if parts.count == 2, parts[0] == "01" { current?.start = time(String(parts[1])) }
            default:
                break
            }
        }
        if let t = current { sheet.tracks.append(t) }
        return sheet.tracks.isEmpty ? nil : sheet
    }

    /// "mm:ss:ff", 75 frames a second.
    static func time(_ s: String) -> Double {
        let p = s.split(separator: ":").map { Double($0) ?? 0 }
        guard p.count == 3 else { return 0 }
        return p[0] * 60 + p[1] + p[2] / 75
    }

    /// The audio file a FILE line means. Rips often say "album.wav" for what is now "album.flac",
    /// or the name was changed: then the only big audio file next to the CUE.
    static func resolve(_ name: String, near cue: URL) -> URL? {
        let dir = cue.deletingLastPathComponent()
        let exact = dir.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: exact.path) { return exact.standardizedFileURL }
        let stem = (name as NSString).deletingPathExtension.lowercased()
        let audio = ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey])) ?? []).filter(Media.isAudio)
        if let same = audio.first(where: { $0.deletingPathExtension().lastPathComponent.lowercased() == stem }) { return same.standardizedFileURL }
        let cueStem = cue.deletingPathExtension().lastPathComponent.lowercased()
        if let same = audio.first(where: { $0.deletingPathExtension().lastPathComponent.lowercased() == cueStem }) { return same.standardizedFileURL }
        let big = audio.filter { ((try? $0.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) > 20_000_000 }
        return big.count == 1 ? big[0].standardizedFileURL : nil
    }

    /// The tracks as parts of audio files. A file that holds a single track from its start is
    /// left alone (a CUE for separate files): only real images are split.
    func entries(near cue: URL) -> [(url: URL, segment: Segment, track: Track)] {
        var out: [(URL, Segment, Track)] = []
        let byFile = Dictionary(grouping: tracks, by: \.file)
        for (name, list) in byFile {
            guard let url = Self.resolve(name, near: cue) else { continue }
            if list.count == 1, list[0].start < 1 { continue }
            let sorted = list.sorted { $0.start < $1.start }
            for (i, t) in sorted.enumerated() {
                out.append((url, Segment(start: t.start, end: i + 1 < sorted.count ? sorted[i + 1].start : nil), t))
            }
        }
        return out.sorted { $0.2.number < $1.2.number }
    }
}
