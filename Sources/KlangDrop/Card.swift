import AppKit
import SwiftUI

/// The window folded into a small card that floats above everything: the cover, the track,
/// the controls and the music's pulse. Drag it anywhere; double-click or ⤢ to unfold.
@MainActor
final class Card {
    static let shared = Card()
    static let size = NSSize(width: 420, height: 132)
    private var panel: FloatingPanel?
    private(set) var visible = false

    func show(near main: NSWindow?) {
        let p = panel ?? make()
        panel = p
        if let saved = UserDefaults.standard.string(forKey: "cardOrigin") {
            p.setFrameOrigin(NSPointFromString(saved))
        } else if let screen = main?.screen ?? NSScreen.main {
            let f = screen.visibleFrame
            p.setFrameOrigin(NSPoint(x: f.maxX - Self.size.width - 24, y: f.maxY - Self.size.height - 24))
        }
        // Back on screen if it was left on a monitor that's gone.
        if !NSScreen.screens.contains(where: { $0.visibleFrame.intersects(p.frame) }), let f = NSScreen.main?.visibleFrame {
            p.setFrameOrigin(NSPoint(x: f.maxX - Self.size.width - 24, y: f.maxY - Self.size.height - 24))
        }
        p.alphaValue = 0
        p.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { $0.duration = 0.25; p.animator().alphaValue = 1 }
        visible = true
    }

    func hide() {
        guard let p = panel, visible else { return }
        visible = false
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.18; p.animator().alphaValue = 0 }) { p.orderOut(nil) }
    }

    private func make() -> FloatingPanel {
        let p = FloatingPanel(contentRect: NSRect(origin: .zero, size: Self.size),
                              styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        let host = FirstClickHostingView(rootView: AnyView(CardView { [weak p] in p }.preferredColorScheme(.dark)))
        host.frame = NSRect(origin: .zero, size: Self.size)
        p.contentView = host
        return p
    }
}

struct CardView: View {
    @ObservedObject private var player = Player.shared
    @ObservedObject private var artwork = Artwork.shared
    let window: () -> NSWindow?
    @State private var hover = false

    var body: some View {
        let item = player.current
        let art = item?.cover.flatMap { artwork.cache[$0] }
        let accent = art?.accent ?? Artwork.fallbackAccent
        ZStack {
            // Background: the cover blurred, darkened.
            Color(red: 0.05, green: 0.05, blue: 0.07)
                .overlay {
                    if let art {
                        Image(nsImage: art.blurred).resizable().aspectRatio(contentMode: .fill).scaleEffect(1.4).opacity(0.85)
                    } else {
                        LinearGradient(colors: [accent.opacity(0.5), .black], startPoint: .topLeading, endPoint: .bottomTrailing)
                    }
                }
                .overlay(LinearGradient(colors: [.black.opacity(0.25), .black.opacity(0.6)], startPoint: .top, endPoint: .bottom))
            // The music's pulse along the bottom.
            SpectrumView(accent: accent).frame(height: 46).opacity(0.5)
                .frame(maxHeight: .infinity, alignment: .bottom).padding(.horizontal, 6).allowsHitTesting(false)
            HStack(spacing: 14) {
                CoverView(art: art, accent: accent, playing: player.state == .playing).frame(width: 100, height: 100)
                VStack(alignment: .leading, spacing: 6) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(item?.info.title ?? "Ничего не играет").font(.system(size: 14, weight: .bold)).lineLimit(1)
                        Text(item?.info.artist ?? player.speaker?.name ?? " ").font(.system(size: 12)).foregroundStyle(.white.opacity(0.65)).lineLimit(1)
                    }
                    .foregroundStyle(.white)
                    .padding(.trailing, hover ? 50 : 0)
                    CardProgress(accent: accent)
                    HStack(spacing: 16) {
                        RoundIcon(symbol: "backward.fill", size: 13) { player.previous() }
                        Button { player.togglePlay() } label: {
                            ZStack {
                                Circle().fill(.white).frame(width: 36, height: 36)
                                if player.state == .loading {
                                    ProgressView().controlSize(.mini).tint(.black)
                                } else {
                                    Image(systemName: player.state == .playing ? "pause.fill" : "play.fill")
                                        .font(.system(size: 15, weight: .bold)).foregroundStyle(.black)
                                        .offset(x: player.state == .playing ? 0 : 1)
                                        .contentTransition(.symbolEffect(.replace))
                                }
                            }
                        }
                        .buttonStyle(PressStyle(scale: 0.88))
                        RoundIcon(symbol: "forward.fill", size: 13) { player.next() }
                        Spacer(minLength: 0)
                        RoundIcon(symbol: "shuffle", size: 11) { player.toggleShuffle() }
                            .foregroundStyle(player.shuffled ? accent : .white)
                            .opacity(player.shuffled ? 1 : 0.7)
                    }
                }
            }
            .padding(16)
            // Unfold / close, on hover.
            HStack(spacing: 6) {
                GlassIcon(symbol: "arrow.up.left.and.arrow.down.right", help: "Развернуть окно") { Windows.expand() }
            }
            .scaleEffect(0.85)
            .padding(8)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            .opacity(hover ? 1 : 0)
        }
        .frame(width: Card.size.width, height: Card.size.height)
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(.white.opacity(0.14)))
        .contentShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .modifier(WindowDrag(window: window))
        .onTapGesture(count: 2) { Windows.expand() }
        .onHover { h in withAnimation(.easeOut(duration: 0.15)) { hover = h } }
        .animation(.easeInOut(duration: 0.4), value: item?.id)
        .contextMenu {
            Button("Развернуть окно") { Windows.expand() }
            Button("Сцена на весь экран") { Stage.shared.show() }
        }
    }
}

/// A thin progress line for the card.
struct CardProgress: View {
    @ObservedObject private var player = Player.shared
    let accent: Color

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 15, paused: player.state != .playing)) { tl in
            let d = max(player.duration, 1)
            let f = CGFloat(min(max(player.livePosition(at: tl.date) / d, 0), 1))
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.18))
                    Capsule().fill(accent).frame(width: f * g.size.width).shadow(color: accent.opacity(0.7), radius: 4)
                }
            }
            .frame(height: 3)
        }
    }
}

/// Buttons in a window that isn't active work on the first click.
final class FirstClickHostingView: NSHostingView<AnyView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
