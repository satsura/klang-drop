import AppKit
import XCTest
@testable import KlangDrop

final class NamesTests: XCTestCase {
    func testTitleFromFileName() {
        XCTAssertEqual(Media.title(fromFileName: "03 - Song.flac"), "Song")
        XCTAssertEqual(Media.title(fromFileName: "03. Song Name.mp3"), "Song Name")
        XCTAssertEqual(Media.title(fromFileName: "1-03 Song.m4a"), "Song")
        XCTAssertEqual(Media.title(fromFileName: "Song.flac"), "Song")
        XCTAssertEqual(Media.title(fromFileName: "1979.mp3"), "1979")
    }

    func testLeadingNumber() {
        XCTAssertEqual(Media.leadingNumber("3/12"), 3)
        XCTAssertEqual(Media.leadingNumber("07"), 7)
        XCTAssertNil(Media.leadingNumber(nil))
        XCTAssertNil(Media.leadingNumber("A"))
    }

    func testOrderByFolderDiscTrackName() {
        func t(_ n: Int?, disc: Int? = nil) -> TrackInfo { var i = TrackInfo(title: "x"); i.number = n; i.disc = disc; return i }
        let files: [(url: URL, info: TrackInfo)] = [
            (URL(fileURLWithPath: "/m/B/01.flac"), t(1)),
            (URL(fileURLWithPath: "/m/A/b.flac"), t(2)),
            (URL(fileURLWithPath: "/m/A/a.flac"), t(1, disc: 2)),
            (URL(fileURLWithPath: "/m/A/c.flac"), t(1)),
            (URL(fileURLWithPath: "/m/A/track10.flac"), t(nil)),
            (URL(fileURLWithPath: "/m/A/track9.flac"), t(nil)),
        ]
        XCTAssertEqual(Media.ordered(files).map(\.url.lastPathComponent), ["c.flac", "b.flac", "track9.flac", "track10.flac", "a.flac", "01.flac"])
    }

    func testParseFFprobe() throws {
        let json = """
        {"streams":[{"codec_name":"flac","sample_rate":"96000","tags":{"TITLE":"Тест"}}],
         "format":{"duration":"183.5","tags":{"ARTIST":"Группа","ALBUM":"Альбом","track":"4/10","DISC":"1"}}}
        """
        let i = try XCTUnwrap(Media.parse(ffprobe: Data(json.utf8), fileName: "04 - x.flac"))
        XCTAssertEqual(i.title, "Тест")
        XCTAssertEqual(i.artist, "Группа")
        XCTAssertEqual(i.album, "Альбом")
        XCTAssertEqual(i.number, 4)
        XCTAssertEqual(i.disc, 1)
        XCTAssertEqual(i.duration, 183.5)
        XCTAssertEqual(i.codec, "flac")
        XCTAssertEqual(i.sampleRate, 96_000)
    }

    func testNativeFormats() {
        let loewe = ["audio/mpeg", "audio/mp4"]
        let marantz = ["audio/flac", "audio/mpeg", "audio/mp4", "audio/wav"]
        XCTAssertEqual(Converter.nativeMime(codec: "mp3", ext: "mp3", sinks: loewe), "audio/mpeg")
        XCTAssertEqual(Converter.nativeMime(codec: "aac", ext: "m4a", sinks: loewe), "audio/mp4")
        XCTAssertNil(Converter.nativeMime(codec: "alac", ext: "m4a", sinks: loewe))
        XCTAssertNil(Converter.nativeMime(codec: "flac", ext: "flac", sinks: loewe))
        XCTAssertEqual(Converter.nativeMime(codec: "flac", ext: "flac", sinks: marantz), "audio/flac")
        XCTAssertNil(Converter.nativeMime(codec: "vorbis", ext: "ogg", sinks: marantz))
    }

    func testRangeHeader() {
        XCTAssertTrue(FileServer.range(nil, size: 100) == (0, 99, false))
        XCTAssertTrue(FileServer.range("bytes=10-", size: 100) == (10, 99, true))
        XCTAssertTrue(FileServer.range("bytes=10-19", size: 100) == (10, 19, true))
        XCTAssertTrue(FileServer.range("bytes=-30", size: 100) == (70, 99, true))
        XCTAssertTrue(FileServer.range("bytes=50-500", size: 100) == (50, 99, true))
    }
}

/// Real files made with ffmpeg: tags, conversion, serving.
final class FilesTests: XCTestCase {
    var dir: URL!

    override func setUpWithError() throws {
        try XCTSkipIf(Tools.ffmpeg == nil, "needs ffmpeg")
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("klangdrop-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("Album"), withIntermediateDirectories: true)
    }

    override func tearDown() {
        if let dir { try? FileManager.default.removeItem(at: dir) }
    }

    /// A 3-second tone with tags.
    func make(_ name: String, codec: [String] = [], volume: String = "0.3", rate: Int = 44_100) async throws -> URL {
        let u = dir.appendingPathComponent(name)
        let ok = await KlangDrop.run(Tools.ffmpeg!, ["-v", "error", "-y", "-f", "lavfi", "-i", "sine=frequency=440:duration=3:sample_rate=\(rate)",
                                           "-af", "volume=\(volume)", "-ac", "2"] + codec +
                                          ["-metadata", "title=Тон", "-metadata", "artist=Тест", "-metadata", "album=Альбом",
                                           "-metadata", "track=2", u.path])
        XCTAssertTrue(ok, "ffmpeg made \(name)")
        return u
    }

    func codec(of u: URL) async -> String {
        await Media.probe(u).codec
    }

    func testExpandWalksFolders() async throws {
        let a = try await make("Album/01 - a.flac")
        _ = try await make("Album/02 - b.mp3")
        try Data("x".utf8).write(to: dir.appendingPathComponent("Album/cover.txt"))
        let files = Media.expand([dir, a])
        XCTAssertEqual(files.count, 2, "folders walked, non-audio skipped, no duplicates")
    }

    func testProbeReadsTags() async throws {
        let u = try await make("Album/x.flac")
        let i = await Media.probe(u)
        XCTAssertEqual(i.title, "Тон")
        XCTAssertEqual(i.artist, "Тест")
        XCTAssertEqual(i.album, "Альбом")
        XCTAssertEqual(i.number, 2)
        XCTAssertEqual(i.codec, "flac")
        XCTAssertEqual(i.duration, 3, accuracy: 0.1)
    }

    func testFlacBecomesAACForLoewe() async throws {
        let u = try await make("Album/hires.flac", rate: 96_000)
        let i = await Media.probe(u)
        let p = try await Converter.shared.prepare(u, info: i, albumKey: "t1", sinks: ["audio/mpeg", "audio/mp4"], level: true)
        XCTAssertEqual(p.mime, "audio/mp4")
        XCTAssertEqual(p.file.pathExtension, "m4a")
        let out = await Media.probe(p.file)
        XCTAssertEqual(out.codec, "aac")
        XCTAssertEqual(out.sampleRate, 48_000, "96 kHz goes down to 48 kHz for AAC")
        XCTAssertEqual(out.duration, 3, accuracy: 0.2)
        // A second time comes from the cache.
        let again = try await Converter.shared.prepare(u, info: i, albumKey: "t1", sinks: ["audio/mpeg", "audio/mp4"], level: true)
        XCTAssertEqual(again, p)
        try? FileManager.default.removeItem(at: p.file)
    }

    func testOpusIsDecodedByFFmpeg() async throws {
        let u = try await make("Album/x.opus", codec: ["-c:a", "libopus"], rate: 48_000)
        let i = await Media.probe(u)
        XCTAssertEqual(i.codec, "opus")
        let p = try await Converter.shared.prepare(u, info: i, albumKey: "t2", sinks: ["audio/mpeg", "audio/mp4"], level: true)
        let out = await codec(of: p.file)
        XCTAssertEqual(out, "aac")
        try? FileManager.default.removeItem(at: p.file)
    }

    func testMP3AndFlacPlayAsTheyAre() async throws {
        let mp3 = try await make("Album/x.mp3")
        let p1 = try await Converter.shared.prepare(mp3, info: await Media.probe(mp3), albumKey: "t3", sinks: ["audio/mpeg", "audio/mp4"], level: true)
        XCTAssertEqual(p1, Prepared(file: mp3, mime: "audio/mpeg"))
        let flac = try await make("Album/x.flac")
        let p2 = try await Converter.shared.prepare(flac, info: await Media.probe(flac), albumKey: "t3", sinks: ["audio/flac", "audio/mp4"], level: true)
        XCTAssertEqual(p2, Prepared(file: flac, mime: "audio/flac"))
    }

    func testWavBecomesFlacOnFlacSpeaker() async throws {
        let u = try await make("Album/x.wav")
        let p = try await Converter.shared.prepare(u, info: await Media.probe(u), albumKey: "t4", sinks: ["audio/flac", "audio/mpeg"], level: true)
        XCTAssertEqual(p.mime, "audio/flac")
        let out = await codec(of: p.file)
        XCTAssertEqual(out, "flac")
        try? FileManager.default.removeItem(at: p.file)
    }

    func testLevellingMakesQuietTrackLouder() async throws {
        let quiet = try await make("Album/quiet.flac", volume: "0.05")
        let p = try await Converter.shared.prepare(quiet, info: await Media.probe(quiet), albumKey: "t5", sinks: ["audio/mp4"], level: true)
        let before = try Loudness.measure(quiet).lufs
        let after = try Loudness.measure(p.file).lufs
        XCTAssertGreaterThan(after - before, 5, "quiet track lifted towards -16 LUFS (\(before) → \(after))")
        try? FileManager.default.removeItem(at: p.file)
    }

    func testCoverFromFolderImage() async throws {
        let u = try await make("Album/x.mp3")
        let img = dir.appendingPathComponent("Album/Cover.JPG")
        try Data([0xFF, 0xD8, 0xFF]).write(to: img)
        let c = await Media.cover(for: u, album: "Альбом")
        XCTAssertEqual(c?.lastPathComponent, "Cover.JPG")
    }

    func testServerServesRanges() async throws {
        let u = try await make("Album/x.mp3")
        let server = FileServer(port: nil)
        server.start()
        XCTAssertGreaterThan(server.port, 0)
        server.publish(u, mime: "audio/mpeg", at: "/f/test.mp3")
        let whole = try Data(contentsOf: u)
        let base = "http://127.0.0.1:\(server.port)"
        let (d1, r1) = try await URLSession.shared.data(from: URL(string: base + "/f/test.mp3")!)
        XCTAssertEqual((r1 as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(d1, whole)
        var req = URLRequest(url: URL(string: base + "/f/test.mp3")!)
        req.setValue("bytes=100-199", forHTTPHeaderField: "Range")
        let (d2, r2) = try await URLSession.shared.data(for: req)
        XCTAssertEqual((r2 as? HTTPURLResponse)?.statusCode, 206)
        XCTAssertEqual(d2, whole[100...199])
        let (_, r3) = try await URLSession.shared.data(from: URL(string: base + "/f/other.mp3")!)
        XCTAssertEqual((r3 as? HTTPURLResponse)?.statusCode, 404, "only published files")
        server.unpublish("/f/test.mp3")
        let (_, r4) = try await URLSession.shared.data(from: URL(string: base + "/f/test.mp3")!)
        XCTAssertEqual((r4 as? HTTPURLResponse)?.statusCode, 404)
    }

    func testLiveStreamGrowsAndIsServed() async throws {
        let u = try await make("Album/live.flac")
        let started = await Converter.shared.live(u, albumKey: "t6", level: true, sampleRate: 44_100)
        let l = try XCTUnwrap(started)
        let server = FileServer(port: nil)
        server.start()
        server.publishGrowing(l.file, mime: "audio/mpeg", at: "/l/x.mp3") { l.running }
        // Asked for at once, while ffmpeg may still be writing: the whole stream arrives.
        let (data, resp) = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(server.port)/l/x.mp3")!)
        XCTAssertEqual((resp as? HTTPURLResponse)?.statusCode, 200)
        while l.running { try await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertEqual(data, try Data(contentsOf: l.file), "the speaker got the complete file")
        let i = await Media.probe(l.file)
        XCTAssertEqual(i.codec, "mp3")
        XCTAssertEqual(i.duration, 3, accuracy: 0.2)
        // Once written, it's an ordinary file with ranges (the speaker can seek).
        var req = URLRequest(url: URL(string: "http://127.0.0.1:\(server.port)/l/x.mp3")!)
        req.setValue("bytes=10-19", forHTTPHeaderField: "Range")
        let (part, r2) = try await URLSession.shared.data(for: req)
        XCTAssertEqual((r2 as? HTTPURLResponse)?.statusCode, 206)
        XCTAssertEqual(part, data[10...19])
        try? FileManager.default.removeItem(at: l.file)
    }

    func testReadyWithoutWork() async throws {
        let mp3 = try await make("Album/r.mp3")
        let flac = try await make("Album/r.flac")
        let loewe = ["audio/mpeg", "audio/mp4"]
        let mi = await Media.probe(mp3)
        XCTAssertNotNil(Converter.shared.ready(mp3, info: mi, sinks: loewe, level: true))
        let fi = await Media.probe(flac)
        XCTAssertNil(Converter.shared.ready(flac, info: fi, sinks: loewe, level: true), "not converted yet")
        let p = try await Converter.shared.prepare(flac, info: fi, albumKey: "t7", sinks: loewe, level: true)
        XCTAssertEqual(Converter.shared.ready(flac, info: fi, sinks: loewe, level: true), p, "converted before: ready at once")
        try? FileManager.default.removeItem(at: p.file)
    }
}

final class ArtTests: XCTestCase {
    func testAccentIsVividAndLight() {
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        Artwork.vivid(NSColor(red: 0.3, green: 0.1, blue: 0.1, alpha: 1)).getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        XCTAssertGreaterThanOrEqual(b, 0.85)
        XCTAssertGreaterThanOrEqual(s, 0.55)
        XCTAssertEqual(min(h, 1 - h), 0, accuracy: 0.02, "keeps the hue (red: 0 or 1)")
    }
}

final class CueTests: XCTestCase {
    let sheet = """
    REM GENRE Rock
    PERFORMER "Кино"
    TITLE "Группа крови"
    FILE "Kino - Gruppa krovi.wav" WAVE
      TRACK 01 AUDIO
        TITLE "Группа крови"
        INDEX 01 00:00:00
      TRACK 02 AUDIO
        TITLE "Закрой за мной дверь, я ухожу"
        PERFORMER "Кино"
        INDEX 00 04:44:10
        INDEX 01 04:46:37
    """

    func testParse() throws {
        let c = try XCTUnwrap(CueSheet.parse(sheet))
        XCTAssertEqual(c.title, "Группа крови")
        XCTAssertEqual(c.performer, "Кино")
        XCTAssertEqual(c.tracks.count, 2)
        XCTAssertEqual(c.tracks[1].title, "Закрой за мной дверь, я ухожу")
        XCTAssertEqual(c.tracks[1].file, "Kino - Gruppa krovi.wav")
        XCTAssertEqual(c.tracks[1].start, 4 * 60 + 46 + 37.0 / 75, accuracy: 0.001, "INDEX 01, not 00")
    }

    func testFileNameWithoutQuotes() throws {
        let c = try XCTUnwrap(CueSheet.parse("FILE album name.flac WAVE\nTRACK 01 AUDIO\nINDEX 01 00:00:00\nTRACK 02 AUDIO\nINDEX 01 01:00:00"))
        XCTAssertEqual(c.tracks[0].file, "album name.flac")
    }

    /// A Windows-1251 CUE next to "album.flac" though it says ".wav"; the image becomes its tracks.
    func testImageInFolder() async throws {
        try XCTSkipIf(Tools.ffmpeg == nil, "needs ffmpeg")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("klangdrop-cue-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let flac = dir.appendingPathComponent("Kino - Gruppa krovi.flac")
        let ok = await KlangDrop.run(Tools.ffmpeg!, ["-v", "error", "-y", "-f", "lavfi", "-i", "sine=frequency=300:duration=6", "-ac", "2", flac.path])
        XCTAssertTrue(ok)
        let short = sheet.replacingOccurrences(of: "04:44:10", with: "00:02:00").replacingOccurrences(of: "04:46:37", with: "00:02:00")
        let cp1251 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.windowsCyrillic.rawValue)))
        try XCTUnwrap(short.data(using: cp1251)).write(to: dir.appendingPathComponent("Kino.cue"))

        let entries = Media.expand([dir])
        XCTAssertEqual(entries.count, 2, "two tracks, not one long file")
        XCTAssertEqual(entries[1].cueTrack?.title, "Закрой за мной дверь, я ухожу", "read as Windows-1251")
        XCTAssertEqual(entries[1].segment?.start ?? 0, 2, accuracy: 0.01)
        XCTAssertNil(entries[1].segment?.end, "the last track runs to the end")
        // The image dropped on its own is split too.
        XCTAssertEqual(Media.expand([flac]).count, 2)

        let file = await Media.probe(flac)
        let info = Media.info(for: entries[0], file: file)
        XCTAssertEqual(info.title, "Группа крови")
        XCTAssertEqual(info.artist, "Кино")
        XCTAssertEqual(info.duration, 2, accuracy: 0.01)

        // Converted, only its part.
        let p = try await Converter.shared.prepare(flac, segment: entries[1].segment, info: Media.info(for: entries[1], file: file),
                                                   albumKey: "cue", sinks: ["audio/mpeg", "audio/mp4"], level: true)
        let out = await Media.probe(p.file)
        XCTAssertEqual(out.codec, "aac")
        XCTAssertEqual(out.duration, 4, accuracy: 0.2)
        try? FileManager.default.removeItem(at: p.file)
        // On a FLAC speaker too (a part can't go as it is).
        let f = try await Converter.shared.prepare(flac, segment: entries[0].segment, info: info,
                                                   albumKey: "cue", sinks: ["audio/flac", "audio/mpeg"], level: true)
        let fo = await Media.probe(f.file)
        XCTAssertEqual(fo.codec, "flac")
        XCTAssertEqual(fo.duration, 2, accuracy: 0.1)
        try? FileManager.default.removeItem(at: f.file)
    }

    /// Separate files listed in a CUE stay separate files.
    func testCueForSeparateFiles() async throws {
        try XCTSkipIf(Tools.ffmpeg == nil, "needs ffmpeg")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("klangdrop-cue2-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        for n in ["01.flac", "02.flac"] {
            _ = await KlangDrop.run(Tools.ffmpeg!, ["-v", "error", "-y", "-f", "lavfi", "-i", "sine=duration=1", dir.appendingPathComponent(n).path])
        }
        try "FILE \"01.flac\" WAVE\nTRACK 01 AUDIO\nINDEX 01 00:00:00\nFILE \"02.flac\" WAVE\nTRACK 02 AUDIO\nINDEX 01 00:00:00\n"
            .write(to: dir.appendingPathComponent("a.cue"), atomically: true, encoding: .utf8)
        let e = Media.expand([dir])
        XCTAssertEqual(e.count, 2)
        XCTAssertTrue(e.allSatisfy { $0.segment == nil })
    }
}

final class LyricsTests: XCTestCase {
    func testLRC() {
        let l = Lyrics(lines: Lyrics.parseLRC("[00:01.00]Раз\n[00:05.50][01:00.00]Два\n[00:10.00]Три"), plain: nil)
        XCTAssertEqual(l.lines.map(\.text), ["Раз", "Два", "Три", "Два"])
        XCTAssertNil(l.current(at: 0.2))
        XCTAssertEqual(l.current(at: 6), 1)
        XCTAssertEqual(l.current(at: 61), 3)
    }

    func testCoverKey() {
        XCTAssertEqual(Media.key("The Wall (Remastered)"), Media.key("the wall"))
        XCTAssertEqual(Media.key("Simon & Garfunkel"), Media.key("Simon and Garfunkel"))
    }
}

final class SpectrumTests: XCTestCase {
    /// Hi-res files (176.4 / 192 kHz): a step between frames longer than the analysis window.
    func testHiResDoesNotCrash() async throws {
        try XCTSkipIf(Tools.ffmpeg == nil, "needs ffmpeg")
        for rate in [44_100, 96_000, 192_000] {
            let u = FileManager.default.temporaryDirectory.appendingPathComponent("klangdrop-sr\(rate)-\(UUID().uuidString).flac")
            defer { try? FileManager.default.removeItem(at: u) }
            let ok = await KlangDrop.run(Tools.ffmpeg!, ["-v", "error", "-y", "-f", "lavfi", "-i", "sine=frequency=1000:duration=2:sample_rate=\(rate)",
                                                         "-ac", "2", "-sample_fmt", "s32", u.path])
            XCTAssertTrue(ok)
            let levels = try Spectrum.analyze(u)
            let frames = levels.count / Spectrum.bands
            XCTAssertEqual(Double(frames), 2 * Spectrum.fps, accuracy: 6, "\(rate) Hz: 30 frames a second")
        }
    }
}
