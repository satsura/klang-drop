import Foundation

/// Song lyrics from LRCLIB (lrclib.net) and NetEase Cloud Music: free, no key, often timed line by line.
struct Lyrics: Equatable {
    struct Line: Equatable, Identifiable {
        let id: Int
        let time: Double
        let text: String
    }
    let lines: [Line]        // timed lines; empty when only plain text is known
    let plain: String?
    var isSynced: Bool { !lines.isEmpty }

    /// Parses LRC: "[mm:ss.xx] text", several time tags per line allowed.
    static func parseLRC(_ s: String) -> [Line] {
        var out: [(Double, String)] = []
        let tag = try! NSRegularExpression(pattern: #"\[(\d+):(\d+(?:\.\d+)?)\]"#)
        for raw in s.components(separatedBy: .newlines) {
            let ns = raw as NSString
            let tags = tag.matches(in: raw, range: NSRange(location: 0, length: ns.length))
            guard let last = tags.last else { continue }
            let text = ns.substring(from: last.range.location + last.range.length).trimmingCharacters(in: .whitespaces)
            for m in tags {
                let t = (Double(ns.substring(with: m.range(at: 1))) ?? 0) * 60 + (Double(ns.substring(with: m.range(at: 2))) ?? 0)
                out.append((t, text))
            }
        }
        return out.sorted { $0.0 < $1.0 }.enumerated().map { Line(id: $0.offset, time: $0.element.0, text: $0.element.1) }
    }

    /// Index of the line being sung at `position`.
    func current(at position: Double) -> Int? {
        lines.lastIndex { $0.time <= position + 0.3 }
    }
}

@MainActor
final class LyricsStore: ObservableObject {
    static let shared = LyricsStore()
    /// Item → lyrics (nil inside: looked for, none found).
    @Published private(set) var found: [UUID: Lyrics?] = [:]
    private var asking = Set<UUID>()

    func lyrics(_ id: UUID?) -> Lyrics? { id.flatMap { found[$0] ?? nil } }
    func checked(_ id: UUID?) -> Bool { id.map { found[$0] != nil } ?? false }

    func load(_ item: Item) async {
        guard found[item.id] == nil, asking.insert(item.id).inserted else { return }
        defer { asking.remove(item.id) }
        let i = item.info
        guard !i.artist.isEmpty, !i.title.isEmpty else { found[item.id] = .some(nil); return }
        let r = await fetch(artist: i.artist, title: i.title, album: i.album, duration: i.duration)
        found[item.id] = .some(r)
    }

    /// LRCLIB first (exact, then a looser search), NetEase for what it misses or has only as plain text.
    private func fetch(artist: String, title: String, album: String, duration: Double) async -> Lyrics? {
        let l = await fromLRCLIB(artist: artist, title: title, album: album, duration: duration)
        if l?.isSynced == true { return l }
        if let n = await fromNetEase(artist: artist, title: title, duration: duration) { return n }
        return l
    }

    private func fromLRCLIB(artist a: String, title n: String, album: String, duration: Double) async -> Lyrics? {
        var c = URLComponents(string: "https://lrclib.net/api/get")!
        c.queryItems = [.init(name: "artist_name", value: a), .init(name: "track_name", value: n)]
        if !album.isEmpty { c.queryItems?.append(.init(name: "album_name", value: album)) }
        if duration > 0 { c.queryItems?.append(.init(name: "duration", value: "\(Int(duration.rounded()))")) }
        if let l = await get(c.url!).flatMap(Self.lyrics(from:)) { return l }
        let artist = Self.mainArtist(a), title = Self.cleanTitle(n)
        for q in [[("artist_name", artist), ("track_name", title)], [("q", "\(artist) \(title)")]] {
            var s = URLComponents(string: "https://lrclib.net/api/search")!
            s.queryItems = q.map { URLQueryItem(name: $0.0, value: $0.1) }
            guard let data = await get(s.url!),
                  let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { continue }
            let ranked = list.sorted {
                abs(($0["duration"] as? Double ?? 0) - duration) < abs(($1["duration"] as? Double ?? 0) - duration)
            }
            for item in ranked.prefix(8) where duration == 0 || abs((item["duration"] as? Double ?? duration) - duration) < 20 {
                if let l = Self.lyrics(from: item) { return l }
            }
        }
        return nil
    }

    private func fromNetEase(artist a: String, title n: String, duration: Double) async -> Lyrics? {
        let artist = Self.mainArtist(a), title = Self.cleanTitle(n)
        var c = URLComponents(string: "https://music.163.com/api/search/get")!
        c.queryItems = [.init(name: "s", value: "\(artist) \(title)"), .init(name: "type", value: "1"), .init(name: "limit", value: "8")]
        guard let data = await get(c.url!, netease: true),
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let songs = (o["result"] as? [String: Any])?["songs"] as? [[String: Any]] else { return nil }
        let want = artist.lowercased().prefix(4)
        for song in songs {
            guard let id = song["id"] as? Int else { continue }
            let length = (song["duration"] as? Double ?? 0) / 1000
            let artists = ((song["artists"] as? [[String: Any]]) ?? []).compactMap { $0["name"] as? String }.joined(separator: " ").lowercased()
            guard duration == 0 || abs(length - duration) < 15, artists.contains(want) else { continue }
            guard let ld = await get(URL(string: "https://music.163.com/api/song/lyric?id=\(id)&lv=1&kv=1&tv=-1")!, netease: true),
                  let lo = try? JSONSerialization.jsonObject(with: ld) as? [String: Any],
                  let lrc = (lo["lrc"] as? [String: Any])?["lyric"] as? String,
                  !lrc.contains("纯音乐") else { continue }   // "pure music": instrumental
            let lines = Lyrics.parseLRC(lrc).filter { !Self.isCredit($0.text) }
            guard lines.filter({ !$0.text.isEmpty }).count >= 3 else { continue }
            let renumbered = lines.enumerated().map { Lyrics.Line(id: $0.offset, time: $0.element.time, text: $0.element.text) }
            return Lyrics(lines: renumbered, plain: renumbered.map(\.text).joined(separator: "\n"))
        }
        return nil
    }

    /// "De-Phazz, Cristian Vivaldi" → "De-Phazz"; "Борис Гребенщиков и Deadушки" → "Борис Гребенщиков".
    /// "Angus & Julia Stone" stays: & is part of many names.
    nonisolated static func mainArtist(_ a: String) -> String {
        let parts = a.components(separatedBy: ", ").first ?? a
        for sep in [" feat. ", " feat ", " ft. ", " Feat. ", " и "] {
            if let r = parts.range(of: sep) { return String(parts[..<r.lowerBound]).trimmingCharacters(in: .whitespaces) }
        }
        return parts.trimmingCharacters(in: .whitespaces)
    }

    /// "Я хочу быть с тобой (1993)" → "Я хочу быть с тобой"; "Song - Remastered 2011" → "Song".
    nonisolated static func cleanTitle(_ n: String) -> String {
        var s = n.trimmingCharacters(in: .whitespaces)
        if let r = s.range(of: #"\s+-\s+.*(remaster|version|edit|mix|live).*$"#, options: [.regularExpression, .caseInsensitive]) {
            s = String(s[..<r.lowerBound])
        }
        while let r = s.range(of: #"\s*[\(\[][^\)\]]*[\)\]]\s*$"#, options: .regularExpression), r.lowerBound > s.startIndex {
            s = String(s[..<r.lowerBound])
        }
        return s.trimmingCharacters(in: .whitespaces)
    }

    /// NetEase puts credits in the lyrics: "作词 : …", "作曲 : …".
    nonisolated static func isCredit(_ line: String) -> Bool {
        line.range(of: #"^\s*(作词|作曲|编曲|制作|混音|母带|和声|录音|监制|出品|词|曲)\s*[:：]"#, options: .regularExpression) != nil
    }

    private func get(_ url: URL, netease: Bool = false) async -> Data? {
        var r = URLRequest(url: url, timeoutInterval: 10)
        if netease {
            r.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)", forHTTPHeaderField: "User-Agent")
            r.setValue("https://music.163.com", forHTTPHeaderField: "Referer")
        } else {
            r.setValue("KlangDrop (https://github.com/satsura/klang-drop)", forHTTPHeaderField: "User-Agent")
        }
        guard let (data, resp) = try? await URLSession.shared.data(for: r),
              (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return data
    }

    private static func lyrics(from data: Data) -> Lyrics? {
        (try? JSONSerialization.jsonObject(with: data) as? [String: Any]).flatMap { lyrics(from: $0) }
    }

    private static func lyrics(from o: [String: Any]) -> Lyrics? {
        if o["instrumental"] as? Bool == true { return Lyrics(lines: [], plain: "Без слов") }
        let synced = (o["syncedLyrics"] as? String).map(Lyrics.parseLRC) ?? []
        let plain = (o["plainLyrics"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !synced.isEmpty || !(plain ?? "").isEmpty else { return nil }
        return Lyrics(lines: synced, plain: plain)
    }
}
