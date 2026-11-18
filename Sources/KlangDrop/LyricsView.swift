import SwiftUI

/// Timed lyrics following the song: the line being sung bright and large, the next ones
/// dimmer, scrolling on by itself. A click on a line jumps there.
struct SyncedLyrics: View {
    @ObservedObject private var player = Player.shared
    let lyrics: Lyrics
    let accent: Color
    var size: CGFloat = 17
    var lines = 0   // 0: a scrolling list; else this many lines around the current one (the stage)

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.2)) { tl in
            let idx = lyrics.current(at: player.livePosition(at: tl.date))
            if lines > 0 {
                window(idx)
            } else {
                LyricsList(lyrics: lyrics, current: idx, accent: accent, size: size)
            }
        }
    }

    /// The stage: a few lines, the current one in the middle.
    private func window(_ idx: Int?) -> some View {
        let c = idx ?? -1
        let half = lines / 2
        return VStack(alignment: .leading, spacing: size * 0.55) {
            ForEach(max(0, c - half + 1)..<min(lyrics.lines.count, max(0, c - half + 1) + lines), id: \.self) { i in
                let line = lyrics.lines[i]
                Text(line.text.isEmpty ? "♪" : line.text)
                    .font(.system(size: i == c ? size * 1.12 : size, weight: i == c ? .heavy : .bold))
                    .foregroundStyle(i == c ? .white : .white.opacity(i < c ? 0.25 : 0.4))
                    .shadow(color: i == c ? accent.opacity(0.8) : .clear, radius: 16)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .animation(.spring(response: 0.5, dampingFraction: 0.85), value: c)
    }
}

private struct LyricsList: View {
    @ObservedObject private var player = Player.shared
    let lyrics: Lyrics
    let current: Int?
    let accent: Color
    let size: CGFloat

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    Color.clear.frame(height: 60)
                    ForEach(lyrics.lines) { line in
                        let on = line.id == current
                        Text(line.text.isEmpty ? "♪" : line.text)
                            .font(.system(size: size, weight: on ? .heavy : .bold))
                            .foregroundStyle(on ? .white : .white.opacity((current ?? -1) > line.id ? 0.28 : 0.45))
                            .shadow(color: on ? accent.opacity(0.7) : .clear, radius: 10)
                            .scaleEffect(on ? 1.04 : 1, anchor: .leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                            .onTapGesture { player.seek(to: line.time) }
                            .id(line.id)
                    }
                    Color.clear.frame(height: 120)
                }
                .padding(.horizontal, 22)
                .animation(.spring(response: 0.45, dampingFraction: 0.85), value: current)
            }
            .onChange(of: current) { _, c in
                if let c { withAnimation(.easeInOut(duration: 0.5)) { proxy.scrollTo(c, anchor: UnitPoint(x: 0, y: 0.35)) } }
            }
            .onAppear { if let c = current { proxy.scrollTo(c, anchor: UnitPoint(x: 0, y: 0.35)) } }
        }
    }
}

/// The "Текст" pane: timed lyrics, else plain text, else why there's nothing.
struct LyricsPane: View {
    @ObservedObject private var player = Player.shared
    @ObservedObject private var store = LyricsStore.shared
    let accent: Color

    var body: some View {
        let id = player.currentId
        Group {
            if let l = store.lyrics(id), l.isSynced {
                SyncedLyrics(lyrics: l, accent: accent)
            } else if let text = store.lyrics(id)?.plain {
                ScrollView {
                    Text(text).font(.system(size: 15, weight: .medium)).foregroundStyle(.white.opacity(0.85))
                        .lineSpacing(6).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(22)
                }
            } else {
                VStack(spacing: 10) {
                    if id != nil && !store.checked(id) {
                        ProgressView().controlSize(.small).tint(.white)
                        Text("Ищу текст…")
                    } else {
                        Image(systemName: "text.quote").font(.system(size: 30, weight: .light))
                        Text(id == nil ? "Ничего не играет" : "Текст не нашёл")
                    }
                }
                .font(.system(size: 13)).foregroundStyle(.white.opacity(0.5))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .id(id)
        .transition(.opacity)
    }
}
