import AppKit
import SwiftUI

/// The stage: the playing track on a whole screen (a TV, a second monitor): a huge cover, the
/// lyrics line by line, the music's pulse across the bottom. Esc or ✕ closes it.
@MainActor
final class Stage: NSObject, NSWindowDelegate {
    static let shared = Stage()
    private var window: NSWindow?

    var shown: Bool { window != nil }

    /// On the screen the main window isn't on, if there are several (the TV); else on this one.
    func show() {
        if let w = window { w.makeKeyAndOrderFront(nil); return }
        let here = Windows.main?.screen ?? NSScreen.main
        let screen = NSScreen.screens.first { $0 != here } ?? here ?? NSScreen.screens[0]
        let w = NSWindow(contentRect: screen.frame, styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
                         backing: .buffered, defer: false, screen: screen)
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.isReleasedWhenClosed = false
        w.collectionBehavior = [.fullScreenPrimary]
        w.backgroundColor = .black
        w.delegate = self
        w.contentView = FirstClickHostingView(rootView: AnyView(StageView { [weak self] in self?.close() }.preferredColorScheme(.dark)))
        w.setFrame(screen.frame, display: true)
        w.makeKeyAndOrderFront(nil)
        window = w
        NSApp.activate()
        // Debug: a 1280×720 window instead of taking the screen.
        if ProcessInfo.processInfo.environment["KLANG_STAGE_WINDOWED"] != nil {
            w.setFrame(NSRect(x: screen.frame.minX + 80, y: screen.frame.minY + 80, width: 1280, height: 720), display: true)
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { if !w.styleMask.contains(.fullScreen) { w.toggleFullScreen(nil) } }
    }

    func close() {
        guard let w = window else { return }
        if w.styleMask.contains(.fullScreen) {
            w.toggleFullScreen(nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { w.close() }
        } else {
            w.close()
        }
    }

    func toggle() { shown ? close() : show() }

    nonisolated func windowWillClose(_ notification: Notification) {
        MainActor.assumeIsolated { window = nil }
    }
}

struct StageView: View {
    @ObservedObject private var player = Player.shared
    @ObservedObject private var artwork = Artwork.shared
    @ObservedObject private var lyrics = LyricsStore.shared
    let close: () -> Void
    @State private var hover = false
    @State private var movedAt = Date()

    var body: some View {
        let item = player.current
        let art = item?.cover.flatMap { artwork.cache[$0] }
        let accent = art?.accent ?? Artwork.fallbackAccent
        let words = lyrics.lyrics(item?.id)
        GeometryReader { g in
            let h = g.size.height
            ZStack {
                Backdrop(art: art, accent: accent)
                Color.black.opacity(0.25)
                VStack(spacing: 0) {
                    HStack(spacing: h * 0.07) {
                        VStack(alignment: .leading, spacing: h * 0.025) {
                            CoverView(art: art, accent: accent, playing: player.state == .playing)
                                .frame(width: h * 0.5, height: h * 0.5)
                            VStack(alignment: .leading, spacing: 6) {
                                Text(item?.info.title ?? "Ничего не играет")
                                    .font(.system(size: h * 0.045, weight: .heavy)).lineLimit(2)
                                Text(item.map { [$0.info.artist, $0.info.album].filter { !$0.isEmpty }.joined(separator: " — ") } ?? "")
                                    .font(.system(size: h * 0.026, weight: .medium)).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                            }
                            .frame(width: h * 0.5, alignment: .leading)
                            .foregroundStyle(.white)
                        }
                        if let words, words.isSynced {
                            SyncedLyrics(lyrics: words, accent: accent, size: h * 0.042, lines: 7)
                                .frame(maxWidth: .infinity)
                                .transition(.opacity)
                        }
                    }
                    .padding(.horizontal, h * 0.09)
                    .frame(maxHeight: .infinity)
                    .animation(.easeInOut(duration: 0.6), value: words != nil)
                    SpectrumView(accent: accent).frame(height: h * 0.16).padding(.horizontal, h * 0.05)
                    StageProgress(accent: accent).padding(.horizontal, h * 0.09).padding(.top, 10).padding(.bottom, h * 0.05)
                }
                // Close, when the mouse moves.
                Button(action: close) {
                    Image(systemName: "xmark").font(.system(size: 14, weight: .bold)).frame(width: 40, height: 40)
                        .background(Circle().fill(.white.opacity(0.15)))
                }
                .buttonStyle(PressStyle())
                .foregroundStyle(.white)
                .padding(28)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                .opacity(hover ? 1 : 0)
            }
        }
        .ignoresSafeArea()
        .onContinuousHover { phase in
            if case .active = phase {
                movedAt = Date()
                if !hover { withAnimation(.easeOut(duration: 0.2)) { hover = true } }
                // The pointer and ✕ hide after 3 s without moving, like in a video player.
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                    guard Date().timeIntervalSince(movedAt) >= 2.9 else { return }
                    withAnimation(.easeOut(duration: 0.4)) { hover = false }
                    NSCursor.setHiddenUntilMouseMoves(true)
                }
            }
        }
        .onExitCommand(perform: close)
        .focusable()
        .focusEffectDisabled()
    }
}

struct StageProgress: View {
    @ObservedObject private var player = Player.shared
    let accent: Color

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: player.state != .playing)) { tl in
            let pos = player.livePosition(at: tl.date)
            let d = max(player.duration, 1)
            HStack(spacing: 14) {
                Text(mmss(pos))
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.18))
                        Capsule().fill(accent).frame(width: CGFloat(min(max(pos / d, 0), 1)) * g.size.width)
                            .shadow(color: accent.opacity(0.8), radius: 8)
                    }
                }
                .frame(height: 6)
                Text(mmss(player.duration))
            }
            .font(.system(size: 15, weight: .semibold).monospacedDigit())
            .foregroundStyle(.white.opacity(0.6))
        }
    }
}
