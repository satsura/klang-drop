import AppKit
import Foundation

/// A dropped file in the queue.
struct Item: Identifiable, Equatable {
    enum Status: Equatable { case waiting, converting, ready, failed(String) }
    let id = UUID()
    let url: URL
    /// A track of a CUE image: this part of the file.
    var segment: Segment?
    var info: TrackInfo
    var cover: URL?
    var status: Status = .waiting

    var albumKey: String { url.deletingLastPathComponent().path + "|" + info.album }
    /// The music this item is: the file, or its part.
    var key: String { url.path + (segment?.key ?? "") }
}

@MainActor
final class Player: ObservableObject {
    static let shared = Player()

    enum State { case idle, loading, playing, paused }

    @Published private(set) var items: [Item] = []
    @Published private(set) var currentId: UUID?
    @Published private(set) var state: State = .idle
    /// The speaker's position at `positionAt`; `livePosition(at:)` runs it on smoothly.
    @Published var position: Double = 0 { didSet { positionAt = Date() } }
    private(set) var positionAt = Date()
    @Published private(set) var duration: Double = 0
    @Published var volume: Double = 0
    @Published private(set) var maxVolume: Double = 100
    @Published var message: String?
    @Published private(set) var adding = false
    @Published private(set) var speaker: SpeakerProfile?
    @Published private(set) var speakers: [SpeakerProfile] = []
    @Published private(set) var searching = false
    @Published var scrubbing = false
    /// The rest of the queue in random order; off puts the original order back.
    @Published private(set) var shuffled = false
    private var originalOrder: [UUID] = []
    @Published var level: Bool {
        didSet { UserDefaults.standard.set(level, forKey: "level"); speakerChanged(resume: true) }
    }

    /// What the speaker was handed for each item (a prepared file): the URL and its MIME type.
    private var handed: [UUID: (url: String, mime: String)] = [:]
    /// The local file behind each handed item.
    private var prepared: [UUID: URL] = [:]
    /// The track that started as a live stream, while it plays.
    private var live: (id: UUID, file: LiveFile, url: String)?
    private var generation = 0
    private var convertTask: Task<Void, Never>?
    private var pollTask: Task<Void, Never>?
    private var lastPosition: Double = 0
    private var lastPollAt = Date()
    private var stoppedPolls = 0
    private var volumeTask: Task<Void, Never>?
    private var activity: NSObjectProtocol?

    var current: Item? { items.first { $0.id == currentId } }
    var currentIndex: Int? { items.firstIndex { $0.id == currentId } }
    var totalDuration: Double { items.reduce(0) { $0 + $1.info.duration } }

    func livePosition(at date: Date) -> Double {
        guard state == .playing, !scrubbing else { return position }
        let p = position + date.timeIntervalSince(positionAt)
        return duration > 0 ? min(p, duration) : p
    }

    private init() {
        level = UserDefaults.standard.object(forKey: "level") as? Bool ?? true
        if let d = UserDefaults.standard.data(forKey: "speaker"), let p = try? JSONDecoder().decode(SpeakerProfile.self, from: d) {
            speaker = p
            Speaker.shared.profile = p
        }
        speakers = (UserDefaults.standard.data(forKey: "speakers")).flatMap { try? JSONDecoder().decode([SpeakerProfile].self, from: $0) } ?? []
    }

    func start() {
        FileServer.shared.start()
        Task.detached(priority: .background) { Converter.cleanCache() }
        pollTask = Task { [weak self] in
            var tick = 0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self else { return }
                await self.poll()
                tick += 1
                if tick % 10 == 0, self.state == .playing || self.state == .paused { await self.readVolume() }
            }
        }
        Task {
            await readVolume()
            await findSpeakers()
        }
    }

    // MARK: Speakers

    func findSpeakers() async {
        searching = true
        defer { searching = false }
        let found = await Discovery.speakers()
        if Discovery.networkBlocked {
            message = "Нет доступа к локальной сети: Системные настройки → Конфиденциальность → Локальная сеть → Klang Drop"
        }
        guard !found.isEmpty else { return }
        speakers = found
        UserDefaults.standard.set(try? JSONEncoder().encode(found), forKey: "speakers")
        // The chosen speaker may have a new address.
        if let s = speaker, let same = found.first(where: { $0.id == s.id }), same != s { use(same) }
        if speaker == nil, found.count == 1 { use(found[0]) }
    }

    /// Switches speakers; what was playing continues on the new one from the same second.
    func use(_ sp: SpeakerProfile) {
        let old = speaker
        guard sp != old else { return }
        let wasPlaying = state == .playing && old?.id != sp.id
        if wasPlaying, let old { Task { try? await Speaker.shared.stop(old) } }
        speaker = sp
        Speaker.shared.profile = sp
        UserDefaults.standard.set(try? JSONEncoder().encode(sp), forKey: "speaker")
        message = nil
        if old?.id != sp.id || old?.sinks != sp.sinks { speakerChanged(resume: wasPlaying) }
        Task { await readVolume() }
    }

    /// Another speaker or levelling setting: files are prepared again for it.
    private func speakerChanged(resume: Bool) {
        for id in handed.keys { FileServer.shared.unpublish(path(id)) }
        handed = [:]
        prepared = [:]
        for i in items.indices where items[i].status != .waiting { items[i].status = .waiting }
        if resume, let id = currentId, state == .playing || state == .paused {
            let at = livePosition(at: Date())
            Task { await startTrack(id, at: at) }
        } else {
            convertAhead()
        }
    }

    // MARK: Queue

    /// Adds dropped files and folders. Starts playing if nothing plays.
    func add(_ urls: [URL], playNow: Bool = false) {
        adding = true
        Task {
            let entries = await Task.detached { Media.expand(urls) }.value
            guard !entries.isEmpty else {
                adding = false
                message = "Здесь нет музыки. Подходят MP3, FLAC, M4A, WAV, AIFF, OGG, Opus и другие."
                return
            }
            // Tags of several files at once (a CUE image is read once for all its tracks).
            let files = Array(Set(entries.map(\.url)))
            var tags: [URL: TrackInfo] = [:]
            await withTaskGroup(of: (URL, TrackInfo).self) { g in
                var next = 0
                func schedule() {
                    guard next < files.count else { return }
                    let u = files[next]; next += 1
                    g.addTask { (u, await Media.probe(u)) }
                }
                for _ in 0..<min(12, files.count) { schedule() }
                for await (u, i) in g { tags[u] = i; schedule() }
            }
            var new = Media.ordered(entries.map { e in
                Item(url: e.url, segment: e.segment,
                     info: Media.info(for: e, file: tags[e.url] ?? TrackInfo(title: Media.title(fromFileName: e.url.lastPathComponent))))
            })
            // One picture per album, found for all albums at once.
            var firsts: [String: (URL, String, String)] = [:]
            for it in new where firsts[it.albumKey] == nil { firsts[it.albumKey] = (it.url, it.info.album, it.info.artist) }
            var covers: [String: URL] = [:]
            await withTaskGroup(of: (String, URL?).self) { g in
                for (key, f) in firsts {
                    // From the files first; for an album without a picture, from iTunes / Deezer.
                    g.addTask {
                        if let local = await Media.cover(for: f.0, album: f.1) { return (key, local) }
                        return (key, await Media.onlineCover(artist: f.2, album: f.1))
                    }
                }
                for await (key, url) in g { if let url { covers[key] = url } }
            }
            for i in new.indices { new[i].cover = covers[new[i].albumKey] }
            for c in Set(covers.values) { Artwork.shared.load(c) }
            adding = false
            message = nil
            let idle = state == .idle || currentId == nil
            items.append(contentsOf: new)
            if shuffled { originalOrder += new.map(\.id) }
            if playNow || idle, let first = new.first {
                await startTrack(first.id)
            } else {
                convertAhead()
                await queueNext(generation)
            }
        }
    }

    func remove(_ ids: Set<UUID>) {
        let removingCurrent = currentId.map(ids.contains) ?? false
        let nextAfter = removingCurrent ? items.dropFirst((currentIndex ?? 0) + 1).first { !ids.contains($0.id) }?.id : nil
        for id in ids where id != live?.id { FileServer.shared.unpublish(path(id)); handed[id] = nil; prepared[id] = nil }
        items.removeAll { ids.contains($0.id) }
        if removingCurrent {
            if state == .playing, let nextAfter {
                Task { await startTrack(nextAfter) }
            } else {
                stopPlayback()
                currentId = nil
            }
        } else {
            Task { await queueNext(generation) }
        }
    }

    func move(from: IndexSet, to: Int) {
        items.move(fromOffsets: from, toOffset: to)
        convertAhead()
        Task { await queueNext(generation) }
    }

    /// Random order for what's after the current track; off: back to the order things were added in.
    func toggleShuffle() {
        let start = (currentIndex ?? -1) + 1
        if !shuffled {
            originalOrder = items.map(\.id)
            if start < items.count { items[start...].shuffle() }
            shuffled = true
        } else {
            let rank = Dictionary(uniqueKeysWithValues: originalOrder.enumerated().map { ($1, $0) })
            items.sort { (rank[$0.id] ?? .max) < (rank[$1.id] ?? .max) }
            shuffled = false
        }
        convertAhead()
        Task { await queueNext(generation) }
    }

    func clear() {
        stopPlayback()
        shuffled = false
        originalOrder = []
        for id in handed.keys { FileServer.shared.unpublish(path(id)) }
        handed = [:]
        prepared = [:]
        items = []
        currentId = nil
        message = nil
    }

    private func stopPlayback() {
        generation += 1
        convertTask?.cancel()
        if state != .idle { Task { try? await Speaker.shared.stop() } }
        state = .idle
        position = 0
        endLive()
        keepAwake(false)
    }

    // MARK: Playback

    func play(_ id: UUID) { Task { await startTrack(id) } }

    func togglePlay() {
        Task {
            switch state {
            case .playing:
                do { try await Speaker.shared.pause(); position = livePosition(at: Date()); state = .paused; keepAwake(false) } catch { show(error) }
            case .paused:
                do { try await Speaker.shared.play(); state = .playing; position = position; keepAwake(true) } catch { show(error) }
            case .idle:
                if let id = currentId ?? items.first?.id { await startTrack(id, at: currentId == nil ? 0 : position) }
            case .loading:
                break
            }
        }
    }

    func next() {
        guard let i = currentIndex, i + 1 < items.count else { return }
        play(items[i + 1].id)
    }

    func previous() {
        if livePosition(at: Date()) > 3 || (currentIndex ?? 0) == 0 { seek(to: 0); return }
        if let i = currentIndex { play(items[i - 1].id) }
    }

    func seek(to seconds: Double) {
        position = seconds
        lastPosition = seconds
        guard state == .playing || state == .paused else { return }
        Task { do { try await Speaker.shared.seek(seconds) } catch { show(error) } }
    }

    func setVolume(_ v: Double) {
        volume = v
        volumeTask?.cancel()
        volumeTask = Task {
            try? await Task.sleep(nanoseconds: 120_000_000)
            guard !Task.isCancelled else { return }
            try? await Speaker.shared.setVolume(Int(v.rounded()))
        }
    }

    /// Volume up or down by a step (5 % of the range).
    func nudgeVolume(_ dir: Double) {
        setVolume(min(maxVolume, max(0, volume + dir * max(1, (maxVolume / 20).rounded()))))
    }

    private func readVolume() async {
        guard speaker != nil else { return }
        if let m = try? await Speaker.shared.maxVolume() { maxVolume = Double(m) }
        if let v = try? await Speaker.shared.volume() { volume = Double(v) }
    }

    private func show(_ error: Error) {
        message = error.localizedDescription
        log("error: \(error.localizedDescription)")
    }

    private func path(_ id: UUID) -> String { "/f/\(id.uuidString)" }

    private func startTrack(_ id: UUID, at seconds: Double = 0) async {
        guard let item = items.first(where: { $0.id == id }) else { return }
        generation += 1
        let gen = generation
        let started = Date()
        currentId = id
        state = .loading
        position = seconds
        lastPosition = seconds
        duration = item.info.duration
        stoppedPolls = 0
        message = nil
        if live?.id != id { endLive() }
        convertAhead()
        loadSpectrum(id)
        do {
            guard let sp = speaker else { throw DropError.noSpeaker }
            let url: String, mime: String
            if let h = handed[id] {
                (url, mime) = h
            } else if Converter.shared.ready(item.url, segment: item.segment, info: item.info, sinks: sp.sinks, level: level) == nil,
                      seconds < 1, !sp.supportsFLAC, sp.sinks.contains("audio/mpeg"),
                      let l = try await startLive(item, speaker: sp) {
                // Not ready yet: start at once as a live stream, the proper file is made meanwhile.
                (url, mime) = (l, "audio/mpeg")
            } else {
                (url, mime) = try await hand(id)
            }
            guard gen == generation else { return }
            try await Speaker.shared.ensureReady()
            guard gen == generation else { return }
            try await Speaker.shared.setURI(url, meta: didl(item, url: url, mime: mime))
            guard gen == generation else { return }
            try await Speaker.shared.play()
            if seconds > 2 {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                if gen == generation { try? await Speaker.shared.seek(seconds) }
            }
            guard gen == generation else { return }
            state = .playing
            position = seconds
            lastPollAt = Date()
            keepAwake(true)
            log(String(format: "start %@ in %.2f s%@", item.url.lastPathComponent, Date().timeIntervalSince(started), url.contains("/l/") ? " (live)" : ""))
            await queueNext(gen)
        } catch {
            guard gen == generation else { return }
            state = .idle
            keepAwake(false)
            show(error)
            // A file that can't be prepared: go on with the next one.
            if case DropError.unplayable = error, let i = items.firstIndex(where: { $0.id == id }), i + 1 < items.count {
                await startTrack(items[i + 1].id)
            }
        }
    }

    private func startLive(_ item: Item, speaker sp: SpeakerProfile) async throws -> String? {
        guard let ip = localIP(toward: sp.ip), FileServer.shared.port > 0 else { throw DropError.noLocalIP }
        guard let l = await Converter.shared.live(item.url, segment: item.segment, albumKey: item.albumKey, level: level, sampleRate: item.info.sampleRate) else { return nil }
        endLive()
        let p = "/l/\(item.id.uuidString).mp3"
        FileServer.shared.publishGrowing(l.file, mime: "audio/mpeg", at: p) { l.running }
        let url = "http://\(ip):\(FileServer.shared.port)\(p)"
        live = (item.id, l, url)
        return url
    }

    private func endLive() {
        guard let l = live else { return }
        live = nil
        l.file.stop()
        FileServer.shared.unpublish("/l/\(l.id.uuidString).mp3")
        let f = l.file.file
        // Give the speaker a moment in case it's still reading the end.
        DispatchQueue.global().asyncAfter(deadline: .now() + 30) { try? FileManager.default.removeItem(at: f) }
    }

    /// Hands the following item to the speaker, so it switches without a pause.
    private func queueNext(_ gen: Int) async {
        guard state == .playing || state == .loading || state == .paused, let i = currentIndex else { return }
        guard i + 1 < items.count else {
            if gen == generation { try? await Speaker.shared.setNext("", meta: "") }
            return
        }
        let next = items[i + 1]
        guard let (url, mime) = try? await hand(next.id), gen == generation,
              currentIndex.map({ $0 + 1 < items.count && items[$0 + 1].id == next.id }) == true
        else { return }
        try? await Speaker.shared.setNext(url, meta: didl(next, url: url, mime: mime))
    }

    /// Prepares an item (if it isn't yet) and publishes it on the file server.
    private func hand(_ id: UUID) async throws -> (String, String) {
        if let h = handed[id] { return h }
        guard let sp = speaker else { throw DropError.noSpeaker }
        guard let item = items.first(where: { $0.id == id }) else { throw DropError.unplayable("убран из очереди") }
        guard let ip = localIP(toward: sp.ip), FileServer.shared.port > 0 else { throw DropError.noLocalIP }
        let quick = Converter.shared.ready(item.url, segment: item.segment, info: item.info, sinks: sp.sinks, level: level)
        if quick == nil { setStatus(id, .converting) }
        do {
            let p = try await Converter.shared.prepare(item.url, segment: item.segment, info: item.info, albumKey: item.albumKey, sinks: sp.sinks, level: level)
            let path = path(id) + "." + p.file.pathExtension.lowercased()
            FileServer.shared.publish(p.file, mime: p.mime, at: path)
            let h = ("http://\(ip):\(FileServer.shared.port)\(path)", p.mime)
            if speaker?.id == sp.id {
                handed[id] = h
                prepared[id] = p.file
            }
            setStatus(id, .ready)
            if id == currentId { loadSpectrum(id) }
            return h
        } catch {
            setStatus(id, .failed(error.localizedDescription))
            throw error
        }
    }

    private func setStatus(_ id: UUID, _ s: Item.Status) {
        if let i = items.firstIndex(where: { $0.id == id }), items[i].status != s { items[i].status = s }
    }

    private func loadSpectrum(_ id: UUID) {
        guard let item = items.first(where: { $0.id == id }) else { return }
        // A CUE track: only its own prepared file has the right music.
        let file = prepared[id] ?? (item.segment == nil ? item.url : nil)
        Task { await SpectrumStore.shared.load(id, source: item.url, key: item.key, file: file) }
        Task { await LyricsStore.shared.load(item) }
    }

    /// Prepares the queue from the current item on: first the loudness of every track (so the
    /// whole album gets one gain), then the files, three at a time in queue order.
    private func convertAhead() {
        convertTask?.cancel()
        let start = currentIndex ?? 0
        let ahead = Array(items.dropFirst(start).filter { handed[$0.id] == nil })
        guard !ahead.isEmpty, let sp = speaker else { return }
        let level = self.level
        convertTask = Task { [weak self] in
            if level, Converter.target(for: sp.sinks) == .aac {
                let toMeasure = ahead.prefix(40).filter { $0.segment == nil && Converter.shared.ready($0.url, info: $0.info, sinks: sp.sinks, level: level) == nil }
                await withTaskGroup(of: Void.self) { g in
                    var it = toMeasure.makeIterator()
                    for _ in 0..<8 { if let x = it.next() { g.addTask { await Converter.shared.measure(x.url, albumKey: x.albumKey) } } }
                    for await _ in g {
                        if Task.isCancelled { g.cancelAll(); return }
                        if let x = it.next() { g.addTask { await Converter.shared.measure(x.url, albumKey: x.albumKey) } }
                    }
                }
            }
            await withTaskGroup(of: Void.self) { g in
                var it = ahead.map(\.id).makeIterator()
                for _ in 0..<3 { if let id = it.next() { g.addTask { _ = try? await self?.hand(id) } } }
                for await _ in g {
                    if Task.isCancelled { g.cancelAll(); return }
                    if let id = it.next() { g.addTask { _ = try? await self?.hand(id) } }
                }
            }
        }
    }

    private func didl(_ item: Item, url: String, mime: String) -> String {
        var art = ""
        if let c = item.cover, let host = URL(string: url)?.host {
            FileServer.shared.publish(c, mime: c.pathExtension.lowercased() == "png" ? "image/png" : "image/jpeg", at: "/a/\(item.id.uuidString)")
            art = "<upnp:albumArtURI>http://\(host):\(FileServer.shared.port)/a/\(item.id.uuidString)</upnp:albumArtURI>"
        }
        return """
        <DIDL-Lite xmlns="urn:schemas-upnp-org:metadata-1-0/DIDL-Lite/" xmlns:dc="http://purl.org/dc/elements/1.1/" \
        xmlns:upnp="urn:schemas-upnp-org:metadata-1-0/upnp/"><item id="\(item.id.uuidString)" parentID="0" restricted="1">\
        <dc:title>\(xmlEscape(item.info.title))</dc:title><dc:creator>\(xmlEscape(item.info.artist))</dc:creator>\
        <upnp:artist>\(xmlEscape(item.info.artist))</upnp:artist><upnp:album>\(xmlEscape(item.info.album))</upnp:album>\(art)\
        <upnp:class>object.item.audioItem.musicTrack</upnp:class>\
        <res protocolInfo="http-get:*:\(mime):*" duration="\(hms(item.info.duration))">\(xmlEscape(url))</res></item></DIDL-Lite>
        """
    }

    // MARK: Following the speaker

    private func isPlaying(_ uri: String, _ id: UUID) -> Bool {
        uri == handed[id]?.url || (live?.id == id && uri == live?.url)
    }

    private func poll() async {
        guard speaker != nil, state == .playing || state == .paused else { return }
        let gen = generation
        guard var info = try? await Speaker.shared.positionInfo(),
              let ts = try? await Speaker.shared.transportState(),
              gen == generation, state == .playing || state == .paused, let i = currentIndex else { return }
        // Some speakers (Loewe after a reconnect) report nonsense like 379:31:03: keep counting instead.
        let now = Date()
        let length = info.duration > 0 ? info.duration : duration
        if length > 0, info.rel > length + 5 {
            info = PositionInfo(rel: min(lastPosition + (ts == "PLAYING" ? now.timeIntervalSince(lastPollAt) : 0), length),
                                duration: info.duration, uri: info.uri)
        }
        lastPollAt = now

        // The speaker moved on to the next item by itself (gapless).
        if i + 1 < items.count, let nu = handed[items[i + 1].id]?.url, info.uri == nu {
            endLive()
            currentId = items[i + 1].id
            position = info.rel
            lastPosition = info.rel
            duration = items[i + 1].info.duration
            stoppedPolls = 0
            loadSpectrum(items[i + 1].id)
            convertAhead()
            await queueNext(generation)
            return
        }
        // Something else plays on the speaker now (radio, Spotify, Bluetooth…).
        if !info.uri.isEmpty, let cur = current, !isPlaying(info.uri, cur.id) {
            state = .idle
            keepAwake(false)
            return
        }
        if info.duration > 0, abs(info.duration - duration) > 1 { duration = info.duration }
        if !scrubbing {
            // The speaker reports whole seconds: steer the smooth clock towards it instead of jumping.
            let predicted = livePosition(at: now)
            let reported = ts == "PLAYING" ? info.rel + 0.5 : info.rel
            position = abs(predicted - reported) > 1.5 || ts != "PLAYING" ? reported : predicted + (reported - predicted) * 0.25
        }

        switch ts {
        case "PLAYING":
            stoppedPolls = 0
            lastPosition = info.rel
            if state != .playing { state = .playing; keepAwake(true) }
        case "PAUSED_PLAYBACK":
            if state != .paused { state = .paused; keepAwake(false) }
        case "STOPPED", "NO_MEDIA_PRESENT":
            guard state == .playing else { break }
            stoppedPolls += 1
            guard stoppedPolls >= 2 else { break }
            let nearEnd = duration > 0 && duration - lastPosition < 6
            if nearEnd, i + 1 < items.count {
                await startTrack(items[i + 1].id)
            } else {
                state = .idle
                position = nearEnd ? 0 : lastPosition
                keepAwake(false)
            }
        default:
            break
        }
    }

    /// The Mac mustn't sleep while the speaker plays from it.
    private func keepAwake(_ on: Bool) {
        if on, activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled, .suddenTerminationDisabled],
                                                             reason: "Music plays on the speaker from this Mac")
        } else if !on, let a = activity {
            ProcessInfo.processInfo.endActivity(a)
            activity = nil
        }
    }
}
