import SwiftUI

struct ContentView: View {
    @ObservedObject private var player = Player.shared
    @ObservedObject private var artwork = Artwork.shared
    @State private var targeted = false
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let art = player.current?.cover.flatMap { artwork.cache[$0] }
        let accent = art?.accent ?? Artwork.fallbackAccent
        GeometryReader { geo in
            ZStack {
                Backdrop(art: art, accent: accent)
                VStack(spacing: 0) {
                    TopBar(accent: accent)
                    if player.items.isEmpty && !player.adding {
                        EmptyStage(accent: accent)
                    } else if geo.size.width >= 820 {
                        HStack(spacing: 0) {
                            NowPlayingPanel(art: art, accent: accent, compact: false)
                                .frame(width: min(460, geo.size.width * 0.46))
                            QueuePanel(accent: accent)
                                .padding(.trailing, 16).padding(.bottom, 16)
                        }
                    } else {
                        NowPlayingPanel(art: art, accent: accent, compact: true)
                        QueuePanel(accent: accent)
                            .padding(.horizontal, 12).padding(.bottom, 12)
                    }
                }
                if targeted {
                    DropOverlay(accent: accent, queueing: !player.items.isEmpty)
                        .transition(.opacity.combined(with: .scale(scale: 1.03)))
                }
            }
            .overlay(alignment: .top) { Toast().padding(.top, 56) }
        }
        .ignoresSafeArea()
        .tint(accent)
        .animation(.easeInOut(duration: 0.25), value: targeted)
        .animation(.spring(response: 0.5, dampingFraction: 0.85), value: player.items.isEmpty)
        .dropDestination(for: URL.self) { urls, _ in
            player.add(urls.filter(\.isFileURL))
            return true
        } isTargeted: { targeted = $0 }
        .background(WindowReader { Windows.main = $0 })
        .onAppear { Windows.openMain = { openWindow(id: "main") } }
    }
}

// MARK: Background

/// The cover spread blurred over the whole window, slowly drifting; the app's colours without one.
struct Backdrop: View {
    let art: Art?
    let accent: Color

    var body: some View {
        // The background drifts very slowly: 15 updates a second are plenty and cost little
        // (an endless SwiftUI animation would redraw it on every screen frame).
        TimelineView(.periodic(from: .now, by: 1.0 / 15)) { tl in
            let phase = (sin(tl.date.timeIntervalSinceReferenceDate * 2 * .pi / 48) + 1) / 2   // 0…1 and back in 48 s
            // Color sets the size: a filled image would make the window's content bigger than the window.
            Color(red: 0.035, green: 0.04, blue: 0.055).overlay {
                Group {
                    if let art {
                        Image(nsImage: art.blurred).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
                            .id(ObjectIdentifier(art.blurred))
                            .transition(.opacity)
                    } else {
                        LinearGradient(colors: [accent.opacity(0.55), Color(red: 0.05, green: 0.2, blue: 0.3), .black],
                                       startPoint: .topLeading, endPoint: .bottomTrailing)
                    }
                }
                .scaleEffect(1.25 + 0.2 * phase)
                .rotationEffect(.degrees(-6 + 12 * phase))
                .opacity(0.8)
            }
        }
        .animation(.easeInOut(duration: 1.2), value: art.map { ObjectIdentifier($0.blurred) })
        .overlay {
            // Depth: dark at the bottom where the queue is, a glow of the cover's colour at the top.
            ZStack {
                LinearGradient(colors: [.black.opacity(0.15), .black.opacity(0.55), .black.opacity(0.78)], startPoint: .top, endPoint: .bottom)
                RadialGradient(colors: [accent.opacity(0.28), .clear], center: .topLeading, startRadius: 10, endRadius: 700)
                    .blendMode(.plusLighter)
            }
        }
        .clipped()
    }
}

// MARK: Top bar

struct TopBar: View {
    @ObservedObject private var player = Player.shared
    let accent: Color

    var body: some View {
        HStack(spacing: 10) {
            Spacer().frame(width: 72)   // the window buttons
            Text("Klang Drop").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white.opacity(0.55))
            Spacer()
            if player.adding {
                ProgressView().controlSize(.small).tint(.white)
            }
            SpeakerChip(accent: accent)
            GlassIcon(symbol: "plus", help: "Добавить файлы или папку (⌘O)") { AppDelegate.openPanel() }
            GlassIcon(symbol: "tv", help: "Сцена на весь экран: на телевизор или второй монитор (⌘⇧F)") { Stage.shared.toggle() }
            GlassIcon(symbol: "rectangle.bottomhalf.inset.filled", help: "Свернуть в карточку (⌘⇧M)") { Windows.collapse() }
            GlassIcon(symbol: "trash", help: "Очистить очередь") { withAnimation { player.clear() } }
                .disabled(player.items.isEmpty).opacity(player.items.isEmpty ? 0.4 : 1)
        }
        .padding(.horizontal, 14)
        .frame(height: 52)
    }
}

struct GlassIcon: View {
    let symbol: String
    let help: String
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12, weight: .semibold))
                .frame(width: 30, height: 30)
                .background(Circle().fill(.white.opacity(hover ? 0.18 : 0.09)))
                .overlay(Circle().strokeBorder(.white.opacity(0.1)))
        }
        .buttonStyle(PressStyle())
        .foregroundStyle(.white.opacity(0.9))
        .onHover { hover = $0 }
        .help(help)
    }
}

/// Which speaker plays; switching carries the music over.
struct SpeakerChip: View {
    @ObservedObject private var player = Player.shared
    let accent: Color
    @State private var open = false
    @State private var hover = false

    var body: some View {
        Button { open.toggle() } label: {
            HStack(spacing: 7) {
                Image(systemName: "hifispeaker.fill").foregroundStyle(accent)
                Text(player.speaker?.name ?? "Выбери колонку").lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).opacity(0.6)
            }
            .font(.system(size: 12, weight: .medium))
            .padding(.horizontal, 12).frame(height: 30)
            .background(Capsule().fill(.white.opacity(hover ? 0.18 : 0.09)))
            .overlay(Capsule().strokeBorder(player.speaker == nil ? accent : .white.opacity(0.1)))
        }
        .buttonStyle(PressStyle())
        .foregroundStyle(.white)
        .onHover { hover = $0 }
        .help("На какой колонке играть")
        .popover(isPresented: $open, arrowEdge: .bottom) { SpeakerList(accent: accent) { open = false } }
    }
}

struct SpeakerList: View {
    @ObservedObject private var player = Player.shared
    let accent: Color
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("ИГРАТЬ НА").font(.system(size: 10, weight: .bold)).foregroundStyle(.secondary)
                .padding(.horizontal, 10).padding(.bottom, 4)
            if player.speakers.isEmpty {
                Text(player.searching ? "Ищу колонки…" : "Колонок пока не нашёл").font(.system(size: 12)).foregroundStyle(.secondary)
                    .padding(10)
            }
            ForEach(player.speakers) { sp in
                let on = sp.id == player.speaker?.id
                Button { player.use(sp); close() } label: {
                    HStack(spacing: 10) {
                        Image(systemName: sp.supportsFLAC ? "hifispeaker.2.fill" : "hifispeaker.fill")
                            .font(.system(size: 13)).frame(width: 32, height: 32)
                            .background(Circle().fill(on ? accent : .white.opacity(0.08)))
                            .foregroundStyle(on ? .black : .white)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(sp.name).font(.system(size: 13, weight: on ? .semibold : .regular))
                            Text(sp.supportsFLAC ? "FLAC, без потерь" : "AAC 320 с этого Mac").font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if on { Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(accent) }
                    }
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .contentShape(Rectangle())
                }
                .buttonStyle(RowHoverStyle())
            }
            Divider().padding(.vertical, 6)
            HStack {
                Button { Task { await player.findSpeakers() } } label: {
                    Label(player.searching ? "Ищу…" : "Найти колонки", systemImage: "arrow.clockwise")
                }
                .disabled(player.searching)
                Spacer()
                if Speaker.shared.canPower {
                    Button { Task { try? await Speaker.shared.setPower(false) }; close() } label: { Label("Выключить", systemImage: "power") }
                }
            }
            .buttonStyle(.borderless).font(.system(size: 12))
            .padding(.horizontal, 10)
            Toggle("Выравнивать громкость", isOn: $player.level)
                .toggleStyle(.switch).controlSize(.mini).font(.system(size: 12))
                .padding(.horizontal, 10).padding(.top, 6)
        }
        .padding(.vertical, 12)
        .frame(width: 300)
    }
}

// MARK: Now playing

struct NowPlayingPanel: View {
    @ObservedObject private var player = Player.shared
    let art: Art?
    let accent: Color
    let compact: Bool

    var body: some View {
        let item = player.current
        if compact {
            HStack(spacing: 18) {
                CoverView(art: art, accent: accent, playing: player.state == .playing).frame(width: 150, height: 150)
                VStack(alignment: .leading, spacing: 10) {
                    TrackTitle(item: item, compact: true)
                    SpectrumView(accent: accent).frame(height: 34)
                    ProgressBar(accent: accent)
                    HStack { Controls(accent: accent, size: 0.85); Spacer(); VolumeControl(accent: accent).frame(width: 130) }
                }
            }
            .padding(.horizontal, 20).padding(.bottom, 14)
        } else {
            VStack(spacing: 0) {
                // The cover takes what's left of the height, up to 400 points.
                GeometryReader { g in
                    let side = min(g.size.width, g.size.height, 400)
                    CoverView(art: art, accent: accent, playing: player.state == .playing)
                        .frame(width: side, height: side)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .padding(.horizontal, 48).padding(.top, 8)
                SpectrumView(accent: accent).frame(height: 50).padding(.horizontal, 40).padding(.top, 14)
                TrackTitle(item: item, compact: false).padding(.horizontal, 32).padding(.top, 8)
                ProgressBar(accent: accent).padding(.horizontal, 36).padding(.top, 14)
                Controls(accent: accent, size: 1).padding(.top, 8)
                VolumeControl(accent: accent).frame(maxWidth: 260).padding(.top, 12).padding(.bottom, 22)
            }
        }
    }
}

struct CoverView: View {
    let art: Art?
    let accent: Color
    let playing: Bool

    var body: some View {
        GeometryReader { g in
            let r = g.size.width * 0.06
            ZStack {
                if let art {
                    Image(nsImage: art.image).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
                        .id(ObjectIdentifier(art.image))
                        .transition(.asymmetric(insertion: .scale(scale: 0.92).combined(with: .opacity), removal: .opacity))
                } else {
                    LinearGradient(colors: [accent.opacity(0.7), Color(red: 0.06, green: 0.18, blue: 0.24)], startPoint: .topLeading, endPoint: .bottomTrailing)
                    Image(systemName: "music.note").font(.system(size: g.size.width * 0.3, weight: .light)).foregroundStyle(.white.opacity(0.75))
                }
            }
            .frame(width: g.size.width, height: g.size.height)
            .clipShape(RoundedRectangle(cornerRadius: r, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: r, style: .continuous).strokeBorder(.white.opacity(0.12)))
            .shadow(color: accent.opacity(playing ? 0.55 : 0.25), radius: playing ? 38 : 18, y: 10)
            .shadow(color: .black.opacity(0.45), radius: 14, y: 8)
            .scaleEffect(playing ? 1 : 0.93)
            .animation(.spring(response: 0.55, dampingFraction: 0.7), value: playing)
            .animation(.spring(response: 0.6, dampingFraction: 0.85), value: art.map { ObjectIdentifier($0.image) })
        }
    }
}

struct TrackTitle: View {
    let item: Item?
    let compact: Bool

    var body: some View {
        VStack(alignment: compact ? .leading : .center, spacing: 3) {
            Text(item?.info.title ?? "Ничего не играет")
                .font(.system(size: compact ? 18 : 22, weight: .bold)).lineLimit(1)
            Text(item.map { [$0.info.artist, $0.info.album].filter { !$0.isEmpty }.joined(separator: " — ") } ?? " ")
                .font(.system(size: compact ? 13 : 14)).foregroundStyle(.white.opacity(0.65)).lineLimit(1)
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, alignment: compact ? .leading : .center)
        .contentTransition(.opacity)
        .animation(.easeInOut(duration: 0.3), value: item?.id)
    }
}

/// Position: a smooth bar between the speaker's readings, drag to seek.
struct ProgressBar: View {
    @ObservedObject private var player = Player.shared
    let accent: Color
    @State private var hover = false
    @State private var dragValue: Double?

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: player.state != .playing)) { tl in
            let d = max(player.duration, 1)
            let pos = dragValue ?? player.livePosition(at: tl.date)
            VStack(spacing: 5) {
                GeometryReader { g in
                    let w = g.size.width
                    let x = CGFloat(min(max(pos / d, 0), 1)) * w
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.16))
                        Capsule().fill(LinearGradient(colors: [accent.opacity(0.85), accent], startPoint: .leading, endPoint: .trailing))
                            .frame(width: max(x, 0))
                            .shadow(color: accent.opacity(0.7), radius: 6)
                        Circle().fill(.white).frame(width: 13, height: 13)
                            .shadow(color: .black.opacity(0.4), radius: 3)
                            .offset(x: x - 6.5)
                            .opacity(hover || dragValue != nil ? 1 : 0)
                    }
                    .frame(height: hover || dragValue != nil ? 7 : 5)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { v in
                            player.scrubbing = true
                            dragValue = Double(min(max(v.location.x / w, 0), 1)) * d
                        }
                        .onEnded { _ in
                            if let v = dragValue { player.seek(to: v) }
                            dragValue = nil
                            player.scrubbing = false
                        })
                    .disabled(player.current == nil || player.state == .idle)
                }
                .frame(height: 14)
                .onHover { h in withAnimation(.easeOut(duration: 0.15)) { hover = h } }
                HStack {
                    Text(mmss(pos))
                    Spacer()
                    Text(player.duration > 0 ? "−" + mmss(max(0, player.duration - pos)) : "")
                }
                .font(.system(size: 11, weight: .medium).monospacedDigit())
                .foregroundStyle(.white.opacity(0.55))
            }
        }
    }
}

struct Controls: View {
    @ObservedObject private var player = Player.shared
    @AppStorage("pane") private var pane = "queue"
    let accent: Color
    let size: CGFloat

    var body: some View {
        HStack(spacing: 30 * size) {
            RoundIcon(symbol: "shuffle", size: 14 * size) { player.toggleShuffle() }
                .foregroundStyle(player.shuffled ? accent : .white)
                .opacity(player.shuffled ? 1 : 0.6)
                .help(player.shuffled ? "Случайный порядок: вкл. (⌘⇧S)" : "Случайный порядок (⌘⇧S)")
            RoundIcon(symbol: "backward.fill", size: 20 * size) { player.previous() }
            Button { player.togglePlay() } label: {
                ZStack {
                    Circle().fill(.white).frame(width: 60 * size, height: 60 * size)
                        .shadow(color: accent.opacity(0.6), radius: player.state == .playing ? 16 : 6)
                    if player.state == .loading {
                        LoadingRing(progress: player.loadProgress, accent: accent, size: 46 * size)
                    } else {
                        Image(systemName: player.state == .playing ? "pause.fill" : "play.fill")
                            .font(.system(size: 24 * size, weight: .bold))
                            .foregroundStyle(.black)
                            .offset(x: player.state == .playing ? 0 : 2)
                            .contentTransition(.symbolEffect(.replace))
                    }
                }
            }
            .buttonStyle(PressStyle(scale: 0.9))
            .help("Играть / пауза (пробел)")
            RoundIcon(symbol: "forward.fill", size: 20 * size) { player.next() }
            RoundIcon(symbol: "quote.bubble", size: 14 * size) { pane = pane == "lyrics" ? "queue" : "lyrics" }
                .foregroundStyle(pane == "lyrics" ? accent : .white)
                .opacity(pane == "lyrics" ? 1 : 0.6)
                .help("Текст песни (⌘L)")
        }
        .disabled(player.items.isEmpty)
        .opacity(player.items.isEmpty ? 0.5 : 1)
    }
}

struct RoundIcon: View {
    let symbol: String
    let size: CGFloat
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: size))
                .foregroundStyle(.white.opacity(hover ? 1 : 0.8))
                .frame(width: size * 2.2, height: size * 2.2)
                .background(Circle().fill(.white.opacity(hover ? 0.12 : 0)))
        }
        .buttonStyle(PressStyle(scale: 0.85))
        .onHover { h in withAnimation(.easeOut(duration: 0.15)) { hover = h } }
    }
}

struct VolumeControl: View {
    @ObservedObject private var player = Player.shared
    let accent: Color
    @State private var hover = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "speaker.fill").font(.system(size: 10))
            GeometryReader { g in
                let frac = CGFloat(player.maxVolume > 0 ? player.volume / player.maxVolume : 0)
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.16))
                    Capsule().fill(.white.opacity(hover ? 1 : 0.8)).frame(width: max(0, frac * g.size.width))
                }
                .frame(height: hover ? 6 : 4)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                    player.setVolume((Double(min(max(v.location.x / g.size.width, 0), 1)) * player.maxVolume).rounded())
                })
            }
            .frame(height: 14)
            .onHover { h in withAnimation(.easeOut(duration: 0.15)) { hover = h } }
            Image(systemName: "speaker.wave.3.fill").font(.system(size: 10))
        }
        .foregroundStyle(.white.opacity(0.6))
        .disabled(player.speaker == nil)
        .help("Громкость колонки (⌘↑ / ⌘↓)")
    }
}

// MARK: Spectrum

/// Bars jumping with the music, glowing in the cover's colour, with a reflection below.
struct SpectrumView: View {
    @ObservedObject private var store = SpectrumStore.shared
    @ObservedObject private var player = Player.shared
    let accent: Color

    var body: some View {
        let levels = store.itemId == player.currentId ? store.levels : []
        // 30 frames a second, like the analysis; drawn by the GPU, glow included.
        TimelineView(.animation(minimumInterval: 1 / 30, paused: player.state != .playing)) { tl in
            let t = player.livePosition(at: tl.date)
            let playing = player.state == .playing
            ZStack {
                bars(levels, t: t, playing: playing).blur(radius: 9).opacity(0.75)
                bars(levels, t: t, playing: playing)
            }
            .padding(16)          // room for the glow, or the GPU layer cuts it off
            .drawingGroup()
            .padding(-16)
        }
        .opacity(levels.isEmpty ? 0.35 : 1)
        .animation(.easeInOut(duration: 0.6), value: levels.isEmpty)
    }

    private func bars(_ levels: [UInt8], t: Double, playing: Bool) -> some View {
        Canvas { gc, size in
            Self.draw(levels, at: t, playing: playing, accent: accent, in: gc, size: size)
        }
    }

    static func draw(_ levels: [UInt8], at t: Double, playing: Bool, accent: Color, in gc: GraphicsContext, size: CGSize) {
        let bands = Spectrum.bands
        let n = levels.count / bands
        func level(_ f: Int, _ b: Int) -> Double {
            guard f >= 0, f < n else { return 0 }
            return Double(levels[f * bands + b]) / 255
        }
        let x = t * Spectrum.fps
        let f = Int(x), frac = x - Double(f)
        let slot = size.width / CGFloat(bands)
        let barW = max(2, slot * 0.62)
        let base = size.height * 0.74              // bars above, their reflection below
        let shading = GraphicsContext.Shading.linearGradient(
            Gradient(colors: [accent, accent.opacity(0.9), .white]),
            startPoint: CGPoint(x: 0, y: base), endPoint: CGPoint(x: 0, y: 0))
        for b in 0..<bands {
            var v = level(f, b) * (1 - frac) + level(f + 1, b) * frac
            // Falling slowly after a hit, like a real meter.
            for k in 1...8 { v = max(v, level(f - k, b) - Double(k) * 0.045) }
            if n == 0 { v = 0 }
            let h = max(2, CGFloat(v) * base)
            let rx = slot * (CGFloat(b) + 0.5) - barW / 2
            let bar = Path(roundedRect: CGRect(x: rx, y: base - h, width: barW, height: h), cornerRadius: barW / 2)
            gc.fill(bar, with: shading)
            let refl = Path(roundedRect: CGRect(x: rx, y: base + 2, width: barW, height: h * 0.32), cornerRadius: barW / 2)
            gc.fill(refl, with: .color(accent.opacity(0.22)))
        }
    }
}

// MARK: Queue

struct QueuePanel: View {
    @ObservedObject private var player = Player.shared
    @ObservedObject private var artwork = Artwork.shared
    let accent: Color
    @State private var selection = Set<UUID>()
    @AppStorage("pane") private var pane = "queue"

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                PaneTabs(selection: $pane, accent: accent)
                if pane == "queue" {
                    Text("\(player.items.count) \(tracksWord(player.items.count)) · \(minutes(player.totalDuration))")
                        .font(.system(size: 12)).foregroundStyle(.white.opacity(0.5))
                        .lineLimit(1)
                        .transition(.opacity)
                }
                Spacer(minLength: 6)
                if pane == "queue" {
                    ClearButton { withAnimation { player.clear() }; selection = [] }
                        .transition(.opacity)
                }
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 14).padding(.top, 14).padding(.bottom, 8)
            if pane == "lyrics" {
                LyricsPane(accent: accent)
            } else {
            ScrollViewReader { proxy in
                List(selection: $selection) {
                    ForEach(Array(player.items.enumerated()), id: \.element.id) { i, item in
                        QueueRow(item: item, number: i + 1, current: item.id == player.currentId,
                                 playing: player.state == .playing, art: item.cover.flatMap { artwork.cache[$0] }, accent: accent)
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                            .listRowInsets(EdgeInsets(top: 1, leading: 6, bottom: 1, trailing: 6))
                            .contentShape(Rectangle())
                            .onTapGesture(count: 2) { player.play(item.id) }
                            .contextMenu {
                                Button("Играть") { player.play(item.id) }
                                Button("Показать в Finder") { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
                                Divider()
                                Button("Убрать из очереди") {
                                    withAnimation { player.remove(selection.contains(item.id) ? selection : [item.id]) }
                                    selection = []
                                }
                            }
                            .tag(item.id)
                            .id(item.id)
                    }
                    .onMove { player.move(from: $0, to: $1) }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .onDeleteCommand { withAnimation { player.remove(selection) }; selection = [] }
                .onChange(of: player.currentId) { _, id in
                    if let id { withAnimation(.easeInOut(duration: 0.4)) { proxy.scrollTo(id, anchor: .center) } }
                }
            }
            }
        }
        .animation(.easeInOut(duration: 0.25), value: pane)
        .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(.black.opacity(0.28)))
        .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(.ultraThinMaterial).opacity(0.5))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(.white.opacity(0.08)))
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private func tracksWord(_ n: Int) -> String {
        let m10 = n % 10, m100 = n % 100
        if m10 == 1 && m100 != 11 { return "трек" }
        if (2...4).contains(m10) && !(12...14).contains(m100) { return "трека" }
        return "треков"
    }

    private func minutes(_ s: Double) -> String {
        let m = Int(s / 60)
        return m >= 60 ? "\(m / 60) ч \(m % 60) мин" : "\(m) мин"
    }
}

struct QueueRow: View {
    let item: Item
    let number: Int
    let current: Bool
    let playing: Bool
    let art: Art?
    let accent: Color
    @State private var hover = false

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                if current {
                    EqualizerIcon(active: playing, color: accent)
                } else {
                    Text("\(number)").font(.system(size: 12, weight: .medium).monospacedDigit()).foregroundStyle(.white.opacity(0.4))
                }
            }
            .frame(width: 22)
            Group {
                if let art {
                    Image(nsImage: art.thumb).resizable().aspectRatio(contentMode: .fill)
                } else {
                    ZStack { Color.white.opacity(0.08); Image(systemName: "music.note").font(.system(size: 13)).foregroundStyle(.white.opacity(0.4)) }
                }
            }
            .frame(width: 40, height: 40)
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(item.info.title).font(.system(size: 13.5, weight: current ? .semibold : .medium))
                    .foregroundStyle(current ? accent : .white).lineLimit(1)
                Text(item.info.artist.isEmpty ? item.url.deletingLastPathComponent().lastPathComponent : item.info.artist)
                    .font(.system(size: 12)).foregroundStyle(.white.opacity(0.55)).lineLimit(1)
            }
            Spacer(minLength: 6)
            status
            Text(item.info.duration > 0 ? mmss(item.info.duration) : "")
                .font(.system(size: 12).monospacedDigit()).foregroundStyle(.white.opacity(0.45))
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(current ? accent.opacity(0.16) : .white.opacity(hover ? 0.07 : 0))
        )
        .onHover { h in withAnimation(.easeOut(duration: 0.12)) { hover = h } }
    }

    @ViewBuilder private var status: some View {
        switch item.status {
        case .converting(let p):
            HStack(spacing: 5) {
                LoadingRing(progress: p > 0 ? p : nil, accent: accent, size: 16, dark: true, showsText: false)
                if p > 0 { Text("\(Int(p * 100))%").font(.system(size: 11, weight: .semibold).monospacedDigit()) }
            }
            .foregroundStyle(.white.opacity(0.6))
            .help("Готовлю для колонки")
        case .failed(let why):
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).help(why)
        case .waiting, .ready:
            EmptyView()
        }
    }
}

/// Four little bars bouncing next to the track that plays.
struct EqualizerIcon: View {
    let active: Bool
    let color: Color

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !active)) { tl in
            let t = tl.date.timeIntervalSinceReferenceDate
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(0..<4, id: \.self) { i in
                    let speed = [5.1, 7.3, 6.2, 8.4][i]
                    let h = active ? 0.3 + 0.7 * abs(sin(t * speed + Double(i))) : 0.25
                    Capsule().fill(color).frame(width: 3, height: 14 * h)
                }
            }
            .frame(height: 14, alignment: .bottom)
        }
    }
}

// MARK: Empty, drop, messages

struct EmptyStage: View {
    @ObservedObject private var player = Player.shared
    let accent: Color

    var body: some View {
        VStack(spacing: 22) {
            Spacer()
            TimelineView(.animation(minimumInterval: 1 / 60)) { tl in
                let t = tl.date.timeIntervalSinceReferenceDate
                ZStack {
                    // Rings spreading out like sound from a speaker.
                    ForEach(0..<3, id: \.self) { i in
                        let p = (t / 3.2 + Double(i) / 3).truncatingRemainder(dividingBy: 1)
                        Circle().strokeBorder(accent.opacity(0.55 * (1 - p)), lineWidth: 2)
                            .frame(width: 120 + 200 * p, height: 120 + 200 * p)
                    }
                    Circle().fill(LinearGradient(colors: [accent, accent.opacity(0.6)], startPoint: .top, endPoint: .bottom))
                        .frame(width: 112, height: 112)
                        .shadow(color: accent.opacity(0.7), radius: 30)
                    Image(systemName: "arrow.down").font(.system(size: 46, weight: .bold)).foregroundStyle(.black.opacity(0.8))
                        .offset(y: sin(t * 2.4) * 5)
                }
                .frame(width: 320, height: 320)
            }
            VStack(spacing: 8) {
                Text("Перетащи сюда музыку").font(.system(size: 26, weight: .bold))
                Text("Файлы или целые папки: MP3, FLAC, M4A, WAV, AIFF, OGG, Opus…\nЧто колонка не играет сама, плеер переделает на лету.")
                    .font(.system(size: 13)).foregroundStyle(.white.opacity(0.6)).multilineTextAlignment(.center)
            }
            .foregroundStyle(.white)
            if player.speaker == nil {
                Label("Сначала выбери колонку вверху справа", systemImage: "hifispeaker.fill")
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(accent)
            }
            Button { AppDelegate.openPanel() } label: {
                Text("Выбрать файлы…").font(.system(size: 13, weight: .semibold))
                    .padding(.horizontal, 20).padding(.vertical, 9)
                    .background(Capsule().fill(.white.opacity(0.12)))
                    .overlay(Capsule().strokeBorder(.white.opacity(0.15)))
            }
            .buttonStyle(PressStyle())
            .foregroundStyle(.white)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct DropOverlay: View {
    let accent: Color
    let queueing: Bool
    @State private var phase: CGFloat = 0
    @State private var bounce = 0

    var body: some View {
        ZStack {
            Rectangle().fill(.ultraThinMaterial)
            Rectangle().fill(accent.opacity(0.12))
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .strokeBorder(accent, style: StrokeStyle(lineWidth: 3, dash: [14, 10], dashPhase: phase))
                .padding(18)
            VStack(spacing: 14) {
                Image(systemName: queueing ? "text.badge.plus" : "play.circle.fill")
                    .font(.system(size: 76, weight: .medium))
                    .foregroundStyle(accent)
                    .symbolEffect(.bounce, value: bounce)
                    .shadow(color: accent.opacity(0.7), radius: 24)
                Text(queueing ? "Отпусти — добавлю в очередь" : "Отпусти — и заиграет")
                    .font(.system(size: 24, weight: .bold)).foregroundStyle(.white)
            }
        }
        .allowsHitTesting(false)
        .onAppear {
            bounce += 1
            withAnimation(.linear(duration: 1).repeatForever(autoreverses: false)) { phase = -24 }
        }
    }
}

struct Toast: View {
    @ObservedObject private var player = Player.shared

    var body: some View {
        Group {
            if let m = player.message {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(m).font(.system(size: 12)).foregroundStyle(.white).lineLimit(3)
                    Button { player.message = nil } label: { Image(systemName: "xmark").font(.system(size: 10, weight: .bold)) }
                        .buttonStyle(.plain).foregroundStyle(.white.opacity(0.6))
                }
                .padding(.horizontal, 16).padding(.vertical, 10)
                .background(Capsule().fill(.black.opacity(0.75)))
                .overlay(Capsule().strokeBorder(.white.opacity(0.12)))
                .shadow(color: .black.opacity(0.4), radius: 12, y: 4)
                .padding(.horizontal, 24)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.4, dampingFraction: 0.8), value: player.message)
    }
}

// MARK: Styles

struct PressStyle: ButtonStyle {
    var scale: CGFloat = 0.94
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.6), value: configuration.isPressed)
    }
}

struct RowHoverStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        HoverRow(configuration: configuration)
    }

    private struct HoverRow: View {
        let configuration: ButtonStyleConfiguration
        @State private var hover = false
        var body: some View {
            configuration.label
                .background(RoundedRectangle(cornerRadius: 8).fill(.primary.opacity(configuration.isPressed ? 0.14 : hover ? 0.07 : 0)))
                .onHover { hover = $0 }
        }
    }
}

/// "Очередь | Текст": the switch above the queue panel.
struct PaneTabs: View {
    @Binding var selection: String
    let accent: Color
    @Namespace private var ns
    @ObservedObject private var lyrics = LyricsStore.shared
    @ObservedObject private var player = Player.shared

    var body: some View {
        HStack(spacing: 2) {
            tab("queue", "Очередь", "list.bullet")
            tab("lyrics", "Текст", "quote.bubble")
        }
        .padding(3)
        .background(Capsule().fill(.white.opacity(0.08)))
    }

    private func tab(_ id: String, _ title: String, _ icon: String) -> some View {
        let on = selection == id
        return Button {
            withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { selection = id }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: icon).font(.system(size: 11, weight: .semibold))
                Text(title).font(.system(size: 13, weight: on ? .bold : .medium))
                // A dot when the playing track has timed lyrics.
                if id == "lyrics", lyrics.lyrics(player.currentId)?.isSynced == true {
                    Circle().fill(accent).frame(width: 5, height: 5)
                }
            }
            .foregroundStyle(on ? .black : .white.opacity(0.75))
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background {
                if on { Capsule().fill(.white).matchedGeometryEffect(id: "tab", in: ns) }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// Progress around the play button while the track gets ready: a ring with percents when it's
/// known how far the file is, a spinning arc otherwise.
struct LoadingRing: View {
    let progress: Double?
    let accent: Color
    let size: CGFloat
    /// On a dark background (the queue); otherwise inside the white play button.
    var dark = false
    var showsText = true

    var body: some View {
        let width = max(2, size * 0.085)
        let track = dark ? Color.white.opacity(0.15) : Color.black.opacity(0.1)
        ZStack {
            Circle().stroke(track, lineWidth: width)
            if let p = progress {
                Circle().trim(from: 0, to: max(0.02, p))
                    .stroke(accent, style: StrokeStyle(lineWidth: width, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.easeOut(duration: 0.3), value: p)
                if showsText {
                    Text("\(Int(p * 100))%")
                        .font(.system(size: size * 0.3, weight: .bold).monospacedDigit())
                        .foregroundStyle(dark ? .white : .black)
                        .contentTransition(.numericText())
                        .animation(.easeOut(duration: 0.2), value: Int(p * 100))
                }
            } else {
                TimelineView(.animation) { tl in
                    let t = tl.date.timeIntervalSinceReferenceDate
                    Circle().trim(from: 0, to: 0.28)
                        .stroke(accent, style: StrokeStyle(lineWidth: width, lineCap: .round))
                        .rotationEffect(.degrees(t.truncatingRemainder(dividingBy: 1) * 360))
                }
            }
        }
        .frame(width: size, height: size)
    }
}

/// "Очистить": empties the queue (and stops the music).
struct ClearButton: View {
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Label("Очистить", systemImage: "trash")
                .font(.system(size: 12, weight: .semibold))
                .padding(.horizontal, 11).padding(.vertical, 6)
                .background(Capsule().fill(.white.opacity(hover ? 0.16 : 0.08)))
        }
        .buttonStyle(PressStyle())
        .foregroundStyle(.white.opacity(hover ? 1 : 0.75))
        .onHover { h in withAnimation(.easeOut(duration: 0.12)) { hover = h } }
        .help("Очистить очередь (⌘⌫)")
    }
}
