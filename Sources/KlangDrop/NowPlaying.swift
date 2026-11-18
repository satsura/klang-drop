import AppKit
import Combine
import MediaPlayer

/// "Now Playing" in Control Center and the media keys (▶︎⏸ ⏮ ⏭ on the keyboard, headphones)
/// drive the speaker.
@MainActor
final class NowPlaying {
    static let shared = NowPlaying()
    private var bag: Set<AnyCancellable> = []
    private var reported: (position: Double, at: Date) = (0, Date())

    func start() {
        let c = MPRemoteCommandCenter.shared()
        let p = Player.shared
        c.playCommand.addTarget { _ in Task { @MainActor in if p.state != .playing { p.togglePlay() } }; return .success }
        c.pauseCommand.addTarget { _ in Task { @MainActor in if p.state == .playing { p.togglePlay() } }; return .success }
        c.togglePlayPauseCommand.addTarget { _ in Task { @MainActor in p.togglePlay() }; return .success }
        c.nextTrackCommand.addTarget { _ in Task { @MainActor in p.next() }; return .success }
        c.previousTrackCommand.addTarget { _ in Task { @MainActor in p.previous() }; return .success }
        c.changePlaybackPositionCommand.addTarget { e in
            guard let e = e as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let t = e.positionTime
            Task { @MainActor in p.seek(to: t) }
            return .success
        }
        // Republish on every change that matters; the position only when it jumps
        // (Control Center runs the clock itself from the rate).
        p.$currentId.sink { [weak self] _ in self?.later() }.store(in: &bag)
        p.$state.sink { [weak self] _ in self?.later() }.store(in: &bag)
        p.$duration.sink { [weak self] _ in self?.later() }.store(in: &bag)
        p.$position.sink { [weak self] pos in
            guard let self else { return }
            let expected = self.reported.position + (p.state == .playing ? Date().timeIntervalSince(self.reported.at) : 0)
            if abs(pos - expected) > 2 { self.later() }
        }.store(in: &bag)
        Artwork.shared.$cache.sink { [weak self] _ in self?.later() }.store(in: &bag)
    }

    /// After the current change has been applied (publishers fire before the value is set).
    private func later() { DispatchQueue.main.async { self.update() } }

    private func update() {
        let p = Player.shared
        let center = MPNowPlayingInfoCenter.default()
        guard let item = p.current else {
            center.nowPlayingInfo = nil
            center.playbackState = .stopped
            return
        }
        let pos = p.livePosition(at: Date())
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: item.info.title,
            MPMediaItemPropertyArtist: item.info.artist,
            MPMediaItemPropertyAlbumTitle: item.info.album,
            MPMediaItemPropertyPlaybackDuration: p.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: pos,
            MPNowPlayingInfoPropertyPlaybackRate: p.state == .playing ? 1.0 : 0.0,
        ]
        if let art = item.cover.flatMap({ Artwork.shared.cache[$0] }) {
            let img = art.image
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: img.size) { _ in img }
        }
        center.nowPlayingInfo = info
        reported = (pos, Date())
        center.playbackState = switch p.state {
        case .playing, .loading: .playing
        case .paused: .paused
        case .idle: .stopped
        }
    }
}
