// AVPlayer 包裝：播放狀態，以及「網址過期就重新解析、跳回原本秒數」。
import AVFoundation
import Combine
import Foundation

let playbackRates: [Float] = [1.0, 1.25, 1.5, 2.0]
let skipBackSeconds: Double = 15
let skipForwardSeconds: Double = 30

/// 59 → "0:59"、3723 → "1:02:03"；NaN 或負數 → "0:00"。
func formatTime(_ seconds: Double) -> String {
    guard seconds.isFinite, seconds > 0 else { return "0:00" }
    let s = Int(seconds)
    let h = s / 3600, m = (s % 3600) / 60, sec = s % 60
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
}

/// 網址到期前 5 分鐘就算過期；沒有到期時間就以解析後 3 小時為限。
func shouldRefresh(expiresAt: Date?, resolvedAt: Date, now: Date) -> Bool {
    if let expiresAt { return now >= expiresAt.addingTimeInterval(-300) }
    return now >= resolvedAt.addingTimeInterval(3 * 3600)
}

@MainActor
final class PlayerModel: ObservableObject {
    @Published private(set) var title: String?
    @Published private(set) var elapsed: Double = 0
    @Published private(set) var duration: Double?
    @Published private(set) var isPlaying = false
    @Published private(set) var isLoading = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var rate: Float = 1.0
    @Published private(set) var volume: Float = 1.0

    /// 標題、播放／暫停、速度、跳轉時呼叫（給 NowPlaying）。
    var onStateChange: (() -> Void)?

    private let resolve: (String) async throws -> Track
    private let now: () -> Date
    private let transport: ChunkTransport?
    private let defaults: UserDefaults
    private static let volumeKey = "volume"
    /// 不設 private：測試要看真正的播放速度與位置。外部請只讀不改。
    let player = AVPlayer()

    private var input: String?             // normalize 後的網址，重新解析用
    private var track: Track?
    private var resolvedAt = Date.distantPast
    private var pendingSeek: Double?       // item 還沒 ready 時要跳到的秒數
    private var inFlightSeek: Double?      // 已送出但還沒完成的 seek 目標（currentTime 還是舊值）
    private var itemWasReady = false
    private var retriedAfterFailure = false
    private var wantsPlay = false          // 使用者最後一次是要播還是要停（重新解析回來時看這個）
    private var statusObservation: NSKeyValueObservation?
    private var loader: ChunkedResourceLoader?   // resourceLoader 的 delegate 是 weak，要自己留著
    private var timeObserver: Any?
    private var notificationTokens: [NSObjectProtocol] = []

    init(resolve: @escaping (String) async throws -> Track = resolveTrack,
         now: @escaping () -> Date = Date.init,
         transport: ChunkTransport? = nil,
         defaults: UserDefaults = .standard) {
        self.resolve = resolve
        self.now = now
        self.transport = transport
        self.defaults = defaults
        // 音量記在 UserDefaults，下次開啟沿用（沒存過就是 100%）。
        if defaults.object(forKey: Self.volumeKey) != nil {
            volume = min(1, max(0, defaults.float(forKey: Self.volumeKey)))
        }
        player.volume = volume

        // 1 秒更新一次就夠，更密只會多耗 CPU。
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 1, preferredTimescale: 1), queue: .main
        ) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self, self.pendingSeek == nil, self.inFlightSeek == nil, time.seconds.isFinite else { return }
                self.elapsed = time.seconds
            }
        }
        let center = NotificationCenter.default
        notificationTokens.append(center.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: nil, queue: .main
        ) { [weak self] note in
            let item = note.object as AnyObject?
            MainActor.assumeIsolated { self?.itemDidFinish(item) }
        })
        notificationTokens.append(center.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime, object: nil, queue: .main
        ) { [weak self] note in
            let item = note.object as AnyObject?
            let error = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
            MainActor.assumeIsolated { self?.itemDidFail(item, error: error) }
        })
    }

    // MARK: - 公開操作

    /// 解析網址並從頭開始播。輸入不是 YouTube 網址時不動目前的播放。
    func open(_ raw: String) async {
        guard !isLoading else { return }
        guard let url = normalizeYouTubeURL(raw) else {
            errorMessage = ResolveError.notYouTube.message
            return
        }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            let t = try await resolve(url)
            input = url
            retriedAfterFailure = false
            load(t, at: 0)
            startPlayback()
        } catch {
            errorMessage = describe(error)
        }
    }

    func togglePlayPause() async {
        if isPlaying { pause() } else { await play() }
    }

    func play() async {
        guard track != nil, !isLoading else { return }
        wantsPlay = true
        let failed = player.currentItem?.status == .failed
        if failed || shouldRefresh(expiresAt: track?.expiresAt, resolvedAt: resolvedAt, now: now()) {
            retriedAfterFailure = false
            guard await refresh(at: resumePosition()), wantsPlay else { return }
        }
        errorMessage = nil
        startPlayback()
    }

    func pause() {
        wantsPlay = false
        player.pause()
        isPlaying = false
        notify()
    }

    func skip(by seconds: Double) {
        guard track != nil else { return }
        jump(to: currentPosition() + seconds)
    }

    func setVolume(_ newVolume: Float) {
        volume = min(1, max(0, newVolume))
        player.volume = volume
        defaults.set(volume, forKey: Self.volumeKey)
    }

    /// 跳到指定秒數（進度條拖動用），夾在 0...duration 之間。
    func jump(to seconds: Double) {
        guard track != nil else { return }
        var target = max(0, seconds)
        if let duration { target = min(target, duration) }
        seek(to: target)
        notify()
    }

    func setRate(_ newRate: Float) {
        rate = newRate
        player.defaultRate = newRate
        if isPlaying { player.rate = newRate }
        notify()
    }

    // MARK: - 內部

    private func describe(_ error: Error) -> String {
        (error as? ResolveError)?.message ?? error.localizedDescription
    }

    /// 先把 elapsed 對齊當下位置（週期更新最多慢 1 秒），再通知 NowPlaying。
    private func notify() {
        elapsed = currentPosition()
        onStateChange?()
    }

    /// 重新解析後要回到的位置；直播沒有固定秒數，直接回到最新進度。
    private func resumePosition() -> Double {
        duration == nil ? 0 : currentPosition()
    }

    private func currentPosition() -> Double {
        if let target = pendingSeek ?? inFlightSeek { return target }
        let s = player.currentTime().seconds
        return s.isFinite ? s : elapsed
    }

    private func load(_ t: Track, at seconds: Double) {
        track = t
        resolvedAt = now()
        title = t.title
        duration = t.duration
        itemWasReady = false
        inFlightSeek = nil
        pendingSeek = seconds > 0 ? seconds : nil
        elapsed = seconds

        let asset: AVURLAsset
        if needsChunkedLoading(t) {
            let l = ChunkedResourceLoader(url: t.audioURL, headers: t.httpHeaders, transport: transport)
            l.onError = { [weak self, weak l] error in
                Task { @MainActor in
                    guard let self, let l, l === self.loader else { return }
                    self.itemDidFail(self.player.currentItem, error: error)
                }
            }
            asset = AVURLAsset(url: l.assetURL)
            asset.resourceLoader.setDelegate(l, queue: l.queue)
            loader = l
        } else {
            asset = AVURLAsset(url: t.audioURL, options: ["AVURLAssetHTTPHeaderFieldsKey": t.httpHeaders])
            loader = nil
        }
        let item = AVPlayerItem(asset: asset)
        statusObservation = item.observe(\.status) { [weak self] item, _ in
            Task { @MainActor in self?.itemStatusChanged(item) }
        }
        player.replaceCurrentItem(with: item)
    }

    /// 重新解析目前的網址，跳回 seconds。成功回傳 true。
    private func refresh(at seconds: Double) async -> Bool {
        guard let input else { return false }
        isLoading = true
        defer { isLoading = false }
        do {
            load(try await resolve(input), at: seconds)
            errorMessage = nil
            return true
        } catch {
            stop(with: describe(error))
            return false
        }
    }

    private func startPlayback() {
        wantsPlay = true
        player.defaultRate = rate
        // 還有待跳的秒數時先不播，等 readyToPlay 跳完再播，免得先冒出一小段 0:00。
        if pendingSeek == nil { player.play() }
        isPlaying = true
        notify()
    }

    private func seek(to seconds: Double, then completion: (() -> Void)? = nil) {
        elapsed = seconds
        if itemWasReady {
            inFlightSeek = seconds
            player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600)) { [weak self] _ in
                Task { @MainActor in
                    // 被後來的 seek 取代時，目標已經換掉，不要清掉別人的
                    if self?.inFlightSeek == seconds { self?.inFlightSeek = nil }
                    completion?()
                }
            }
        } else {
            pendingSeek = seconds
        }
    }

    private func stop(with message: String) {
        wantsPlay = false
        player.pause()
        isPlaying = false
        errorMessage = message
        notify()
    }

    private func itemStatusChanged(_ item: AVPlayerItem) {
        guard item === player.currentItem else { return }
        switch item.status {
        case .readyToPlay:
            itemWasReady = true
            if let target = pendingSeek {
                pendingSeek = nil
                seek(to: target) { [weak self] in
                    guard let self, self.wantsPlay, item === self.player.currentItem else { return }
                    self.player.play()
                }
            }
        case .failed:
            itemDidFail(item, error: item.error)
        default:
            break
        }
    }

    private func itemDidFinish(_ item: AnyObject?) {
        guard item === player.currentItem else { return }
        isPlaying = false
        player.pause()
        seek(to: 0)
        notify()
    }

    /// 曾經能播（網址中途過期或斷線）才自動重新解析一次；否則停下並顯示錯誤。
    private func itemDidFail(_ item: AnyObject?, error: Error?) {
        // 同一次失敗常會同時收到 status=.failed 和 FailedToPlayToEndTime；重新解析中就忽略後到的。
        guard item === player.currentItem, !isLoading else { return }
        let message = "播放失敗：\(error?.localizedDescription ?? "未知錯誤")"
        guard itemWasReady, !retriedAfterFailure, isPlaying else {
            stop(with: message)
            return
        }
        retriedAfterFailure = true
        let position = resumePosition()
        isLoading = true                   // 同步設好，Task 開始前到的第二個失敗訊號才會被擋掉
        Task {
            if await refresh(at: position), wantsPlay { startPlayback() }
        }
    }
}
