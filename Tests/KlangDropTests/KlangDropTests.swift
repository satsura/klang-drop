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
