// 接上 macOS「正在播放」（控制中心）與鍵盤／耳機的媒體鍵。
import MediaPlayer

@MainActor
final class NowPlaying {
    private let model: PlayerModel

    init(model: PlayerModel) {
        self.model = model
        model.onStateChange = { [weak self] in self?.update() }
        registerCommands()
    }

    /// 只在狀態改變時更新；系統會用 playbackRate 自己推算進度，不用每秒更新。
    private func update() {
        let center = MPNowPlayingInfoCenter.default()
        guard let title = model.title else {
            center.nowPlayingInfo = nil
            center.playbackState = .stopped
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: title,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: model.elapsed,
            MPNowPlayingInfoPropertyPlaybackRate: model.isPlaying ? Double(model.rate) : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
        ]
        if let duration = model.duration {
            info[MPMediaItemPropertyPlaybackDuration] = duration
        } else {
            info[MPNowPlayingInfoPropertyIsLiveStream] = true
        }
        center.nowPlayingInfo = info
        center.playbackState = model.isPlaying ? .playing : .paused
    }

    private func registerCommands() {
        let c = MPRemoteCommandCenter.shared()

        c.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in await self?.model.play() }
            return .success
        }
        c.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.model.pause() }
            return .success
        }
        c.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in await self?.model.togglePlayPause() }
            return .success
        }

        c.skipForwardCommand.preferredIntervals = [NSNumber(value: skipForwardSeconds)]
        c.skipForwardCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.model.skip(by: skipForwardSeconds) }
            return .success
        }
        c.skipBackwardCommand.preferredIntervals = [NSNumber(value: skipBackSeconds)]
        c.skipBackwardCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.model.skip(by: -skipBackSeconds) }
            return .success
        }

        c.changePlaybackRateCommand.supportedPlaybackRates = playbackRates.map { NSNumber(value: $0) }
        c.changePlaybackRateCommand.addTarget { [weak self] event in
            guard let rate = (event as? MPChangePlaybackRateCommandEvent)?.playbackRate else { return .commandFailed }
            Task { @MainActor in self?.model.setRate(rate) }
            return .success
        }

        for unused in [c.nextTrackCommand, c.previousTrackCommand, c.seekForwardCommand,
                       c.seekBackwardCommand, c.changePlaybackPositionCommand, c.stopCommand] {
            unused.isEnabled = false
        }
    }
}
