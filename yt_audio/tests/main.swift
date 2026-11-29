// 不靠 XCTest 的小測試程式：bash yt_audio/run_tests.sh
// 需要網路的測試：YT_AUDIO_NETWORK_TEST=1 bash yt_audio/run_tests.sh
import Foundation

var failures = 0
func check(_ ok: Bool, _ name: String) {
    if !ok {
        print("FAIL: \(name)")
        failures += 1
    }
}

// MARK: - normalizeYouTubeURL

check(normalizeYouTubeURL("https://www.youtube.com/watch?v=jNQXAC9IVRw") == "https://www.youtube.com/watch?v=jNQXAC9IVRw", "watch url")
check(normalizeYouTubeURL("  https://youtu.be/jNQXAC9IVRw?t=10 \n") == "https://youtu.be/jNQXAC9IVRw?t=10", "youtu.be + trim")
check(normalizeYouTubeURL("https://m.youtube.com/watch?v=abc&list=PL123") != nil, "mobile + list")
check(normalizeYouTubeURL("https://www.youtube.com/shorts/abc") != nil, "shorts")
check(normalizeYouTubeURL("https://www.youtube.com/live/abc") != nil, "live")
check(normalizeYouTubeURL("youtube.com/watch?v=abc") == "https://youtube.com/watch?v=abc", "no scheme gets https")
check(normalizeYouTubeURL("") == nil, "empty")
check(normalizeYouTubeURL("hello world") == nil, "plain text")
check(normalizeYouTubeURL("https://vimeo.com/123") == nil, "other site")
check(normalizeYouTubeURL("https://www.youtube.com/") == nil, "youtube home, no video")
check(normalizeYouTubeURL("https://www.youtube.com/@somechannel") == nil, "channel page")

// MARK: - parseTrack

let full = #"{"id":"jNQXAC9IVRw","title":"Me at the zoo","duration":19,"url":"https://rr4.googlevideo.com/videoplayback?expire=1795957326&x=1","http_headers":{"User-Agent":"UA"}}"#
if let t = try? parseTrack(Data(full.utf8)) {
    check(t.id == "jNQXAC9IVRw" && t.title == "Me at the zoo" && t.duration == 19, "parse basic fields")
    check(t.httpHeaders == ["User-Agent": "UA"], "parse headers")
    check(t.expiresAt == Date(timeIntervalSince1970: 1795957326), "parse expire")
} else {
    check(false, "parse full json")
}
let live = #"{"id":"x","title":"Live","duration":null,"url":"https://a.googlevideo.com/v"}"#
if let l = try? parseTrack(Data(live.utf8)) {
    check(l.duration == nil && l.expiresAt == nil && l.httpHeaders.isEmpty, "live: no duration/expire/headers")
} else {
    check(false, "parse live json")
}
check((try? parseTrack(Data("not json".utf8))) == nil, "garbage throws")
check((try? parseTrack(Data(#"{"id":"x","title":"t"}"#.utf8))) == nil, "missing url throws")

// MARK: - lastErrorLine

let se = "WARNING: old version\nERROR: [youtube] abc: Private video\n"
check(lastErrorLine(se) == "ERROR: [youtube] abc: Private video", "pick ERROR line")
check(lastErrorLine("WARNING: a\nsomething broke\n\n") == "something broke", "fallback last non-empty")

// MARK: - findYtDlp

check(findYtDlp(searchDirs: ["/a", "/b"], isExecutable: { $0 == "/b/yt-dlp" }) == "/b/yt-dlp", "find in second dir")
check(findYtDlp(searchDirs: ["/a"], isExecutable: { _ in false }) == nil, "not found")
check(defaultYtDlpSearchDirs().contains("/opt/homebrew/bin"), "default dirs include homebrew")

// MARK: - formatTime / shouldRefresh

check(formatTime(59) == "0:59" && formatTime(605) == "10:05" && formatTime(3723) == "1:02:03", "formatTime")
check(formatTime(.nan) == "0:00" && formatTime(-3) == "0:00", "formatTime bad input")

let t0 = Date(timeIntervalSince1970: 1_000_000)
check(!shouldRefresh(expiresAt: t0.addingTimeInterval(3600), resolvedAt: t0, now: t0), "fresh url")
check(shouldRefresh(expiresAt: t0.addingTimeInterval(3600), resolvedAt: t0, now: t0.addingTimeInterval(3600 - 299)), "within 5 min of expire")
check(!shouldRefresh(expiresAt: nil, resolvedAt: t0, now: t0.addingTimeInterval(3 * 3600 - 1)), "no expire, < 3h")
check(shouldRefresh(expiresAt: nil, resolvedAt: t0, now: t0.addingTimeInterval(3 * 3600)), "no expire, >= 3h")

// MARK: - PlayerModel（假的 resolver，不碰網路）

// 指向不存在的本機檔：AVPlayer 會很快失敗，且從沒 readyToPlay 過。
func fakeTrack(_ expire: Date?) -> Track {
    Track(id: "abc", title: "Episode", duration: nil, audioURL: URL(fileURLWithPath: "/nonexistent/yt_audio_test.m4a"),
          httpHeaders: [:], expiresAt: expire)
}
var calls = 0
var clock = t0
let m = PlayerModel(resolve: { _ in calls += 1; return fakeTrack(clock.addingTimeInterval(3600)) }, now: { clock })

await m.open("hello")
check(calls == 0 && m.errorMessage == ResolveError.notYouTube.message, "non-youtube input: no resolve, shows error")

await m.open("https://youtu.be/abc")
check(calls == 1 && m.title == "Episode" && m.duration == nil && m.errorMessage == nil, "open sets title, live has no duration")
check(m.isPlaying && !m.isLoading, "open starts playing")

m.setRate(1.5)
check(m.rate == 1.5, "set rate")
m.pause()
check(!m.isPlaying, "pause")

clock = t0.addingTimeInterval(7200)          // 過期了
await m.togglePlayPause()
check(calls == 2 && m.isPlaying && m.rate == 1.5, "resume after expiry re-resolves, keeps rate")

await m.open("hello")
check(m.title == "Episode" && m.errorMessage != nil, "bad input keeps current track")

// 從沒 ready 過的 item 失敗：不自動重新解析，停下並顯示錯誤
let callsBefore = calls
try? await Task.sleep(nanoseconds: 2_000_000_000)
check(calls == callsBefore, "never-ready failure does not auto re-resolve")
check(!m.isPlaying && m.errorMessage != nil, "never-ready failure stops and shows error")

let failing = PlayerModel(resolve: { _ in throw ResolveError.ytDlpFailed("ERROR: Private video") })
await failing.open("https://youtu.be/abc")
check(failing.errorMessage?.contains("Private video") == true && failing.title == nil && !failing.isLoading, "resolver error shown")

// MARK: - PlayerModel：可以真的播的本機檔（靜音 WAV）

func makeSilentWav(seconds: Int) -> URL {
    let rate = 8000, samples = rate * seconds
    var d = Data()
    func u32(_ v: Int) { var x = UInt32(v).littleEndian; d.append(Data(bytes: &x, count: 4)) }
    func u16(_ v: Int) { var x = UInt16(v).littleEndian; d.append(Data(bytes: &x, count: 2)) }
    d.append(Data("RIFF".utf8)); u32(36 + samples * 2); d.append(Data("WAVEfmt ".utf8))
    u32(16); u16(1); u16(1); u32(rate); u32(rate * 2); u16(2); u16(16)
    d.append(Data("data".utf8)); u32(samples * 2); d.append(Data(count: samples * 2))
    let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("yt_audio_silence.wav")
    try? d.write(to: url)
    return url
}

let wav = makeSilentWav(seconds: 120)
let local = PlayerModel(resolve: { _ in
    Track(id: "w", title: "Silence", duration: 120, audioURL: wav, httpHeaders: [:], expiresAt: nil)
})
await local.open("https://youtu.be/w")
try? await Task.sleep(nanoseconds: 1_500_000_000)
local.pause()
let start = local.elapsed
local.skip(by: skipForwardSeconds)
local.skip(by: -skipBackSeconds)      // 第一次 seek 還沒完成就再跳
check(abs(local.elapsed - (start + 15)) < 0.5, "rapid skips accumulate (start \(start), got \(local.elapsed))")
try? await Task.sleep(nanoseconds: 1_000_000_000)
let playerTime = local.elapsed
check(abs(playerTime - (start + 15)) < 0.5, "player ends at accumulated position (got \(playerTime))")

// 進度條拖到指定秒數：夾在 0...duration 之間
local.jump(to: 50)
check(abs(local.elapsed - 50) < 0.01, "jump to 50 (got \(local.elapsed))")
try? await Task.sleep(nanoseconds: 500_000_000)
check(abs((local.player.currentItem?.currentTime().seconds ?? 0) - 50) < 0.5, "player lands at 50")
local.jump(to: 500)
check(local.elapsed == 120, "jump past end clamps to duration (got \(local.elapsed))")
local.jump(to: -5)
check(local.elapsed == 0, "jump before start clamps to 0 (got \(local.elapsed))")
local.jump(to: start + 15)
try? await Task.sleep(nanoseconds: 500_000_000)

// 狀態改變時交給 NowPlaying 的 elapsed 要是當下位置，不是最多慢 1 秒的舊值
var reported: Double = -1
local.onStateChange = { reported = local.elapsed }
await local.play()
try? await Task.sleep(nanoseconds: 2_600_000_000)
local.setRate(1.25)
check(abs(reported - (start + 15 + 2.6)) < 0.35, "elapsed fresh on state change (expected ~\(start + 17.6), got \(reported))")
local.pause()

// MARK: - 音量（記在 UserDefaults，下次開啟沿用）

let volumeDefaults = UserDefaults(suiteName: "yt_audio_tests")!
volumeDefaults.removePersistentDomain(forName: "yt_audio_tests")
let v1 = PlayerModel(resolve: { _ in fakeTrack(nil) }, defaults: volumeDefaults)
check(v1.volume == 1.0 && v1.player.volume == 1.0, "volume defaults to 100%")
v1.setVolume(0.3)
check(v1.volume == 0.3 && v1.player.volume == 0.3, "set volume")
v1.setVolume(1.5)
check(v1.volume == 1.0, "volume clamps to 1")
v1.setVolume(-1)
check(v1.volume == 0, "volume clamps to 0")
v1.setVolume(0.45)
let v2 = PlayerModel(resolve: { _ in fakeTrack(nil) }, defaults: volumeDefaults)
check(v2.volume == 0.45 && v2.player.volume == 0.45, "volume remembered across launches (got \(v2.volume))")
volumeDefaults.removePersistentDomain(forName: "yt_audio_tests")

// MARK: - 分段抓取（YouTube 拒絕超過約 10 MB 的 Range 請求）

check(parseContentRangeTotal("bytes 0-1/210987172") == 210987172, "content-range total")
check(parseContentRangeTotal("bytes 0-1/*") == nil && parseContentRangeTotal(nil) == nil, "content-range unknown total")
check(chunkRange(offset: 0, end: 10_000_000, chunkSize: 1_048_576) == 0...1_048_575, "first chunk")
check(chunkRange(offset: 9_500_000, end: 10_000_000, chunkSize: 1_048_576) == 9_500_000...10_000_000, "last chunk clipped to end")
let hlsJSON = #"{"id":"l","title":"Live","url":"https://manifest.googlevideo.com/x/index.m3u8","protocol":"m3u8_native"}"#
check((try? parseTrack(Data(hlsJSON.utf8)))?.isHLS == true, "m3u8 protocol is HLS")
let hlsPathExpire = #"{"id":"h","title":"H","duration":13037,"url":"https://manifest.googlevideo.com/api/manifest/hls_playlist/expire/1795959776/ei/abc/file/index.m3u8","protocol":"m3u8_native"}"#
check((try? parseTrack(Data(hlsPathExpire.utf8)))?.expiresAt == Date(timeIntervalSince1970: 1795959776), "HLS expire read from path")
check((try? parseTrack(Data(full.utf8)))?.isHLS == false, "https protocol is not HLS")

check(ChunkFetchError(status: 403).errorDescription?.contains("pip install -U yt-dlp") == true, "403 message tells how to update yt-dlp")

// 舊版 yt-dlp 的網址：開頭（取長度）可以讀，後面的資料 403。不能無聲地一直等，要停下並顯示錯誤
@Sendable func forbiddenAfterStart(_ req: URLRequest) async throws -> (Data, URLResponse) {
    let url = req.url!
    if req.value(forHTTPHeaderField: "Range") == "bytes=0-1" {
        let r = HTTPURLResponse(url: url, statusCode: 206, httpVersion: nil,
                                headerFields: ["Content-Range": "bytes 0-1/50000000"])!
        return (Data([0, 0]), r)
    }
    throw ChunkFetchError(status: 403)
}
let forbidden = PlayerModel(resolve: { _ in
    Track(id: "f", title: "Forbidden", duration: 3000, audioURL: URL(string: "https://example.invalid/a.m4a")!,
          httpHeaders: [:], expiresAt: nil)
}, transport: forbiddenAfterStart)
await forbidden.open("https://youtu.be/f")
try? await Task.sleep(nanoseconds: 3_000_000_000)
check(!forbidden.isPlaying && forbidden.errorMessage?.contains("yt-dlp") == true,
      "chunk 403 surfaces error (playing \(forbidden.isPlaying), error \(forbidden.errorMessage ?? "nil"))")

// MARK: - Review 修正

// yt-dlp 卡住：逾時要結束並丟 timedOut
let started = Date()
do {
    _ = try await runProcess(executable: "/bin/sleep", arguments: ["5"], timeout: 0.5)
    check(false, "hung process should time out")
} catch let e as ResolveError {
    check(e == .timedOut, "hung process throws timedOut (got \(e))")
} catch {
    check(false, "hung process wrong error \(error)")
}
check(Date().timeIntervalSince(started) < 3, "timeout returns promptly")
check(ytDlpFormat == "234/233/bestaudio[ext=m4a]/bestaudio/worst", "format prefers HLS audio (234/233), falls back to m4a, then worst for live")

// 重新解析途中按暫停：解析完不能自己開始播
var slowClock = t0
let slow = PlayerModel(resolve: { _ in
    try? await Task.sleep(nanoseconds: 300_000_000)
    return fakeTrack(slowClock.addingTimeInterval(3600))
}, now: { slowClock })
await slow.open("https://youtu.be/abc")
slow.pause()
slowClock = t0.addingTimeInterval(7200)
let resuming = Task { await slow.play() }
try? await Task.sleep(nanoseconds: 100_000_000)
slow.pause()
await resuming.value
check(!slow.isPlaying, "pause during re-resolve wins")

// 暫停過期後再播：要回到暫停的位置，而且不能先從 0:00 冒出聲音
var wavClock = t0
var wavCalls = 0
let resume = PlayerModel(resolve: { _ in
    wavCalls += 1
    return Track(id: "w", title: "Silence", duration: 120, audioURL: wav, httpHeaders: [:], expiresAt: wavClock.addingTimeInterval(3600))
}, now: { wavClock })
await resume.open("https://youtu.be/w")
try? await Task.sleep(nanoseconds: 2_000_000_000)
resume.pause()
let pausedAt = resume.elapsed
wavClock = t0.addingTimeInterval(7200)
await resume.play()
var minPlayerTime = Double.infinity
for _ in 0..<50 {
    // 還沒跳轉前 currentTime 是 0 但沒在播；只看真的往前走的時間
    if let t = resume.player.currentItem?.currentTime().seconds, t.isFinite, t > 0.001 { minPlayerTime = min(minPlayerTime, t) }
    try? await Task.sleep(nanoseconds: 20_000_000)
}
check(wavCalls == 2, "expired resume re-resolves")
check(minPlayerTime >= pausedAt - 0.5, "no blip from 0:00 on resume (paused \(pausedAt), min \(minPlayerTime))")
let resumedTime = resume.player.currentItem?.currentTime().seconds ?? 0
check(resume.isPlaying && resumedTime > pausedAt + 0.3, "resumes from paused position (paused \(pausedAt), now \(resumedTime))")

// 還有待跳的秒數（item 還沒 ready）時先不播，免得先從 0:00 冒出聲音
let pendingModel = PlayerModel(resolve: { _ in
    Track(id: "p", title: "Pending", duration: 100, audioURL: URL(fileURLWithPath: "/nonexistent/yt_audio_test.m4a"),
          httpHeaders: [:], expiresAt: nil)
})
await pendingModel.open("https://youtu.be/p")
pendingModel.pause()
pendingModel.skip(by: skipForwardSeconds)
await pendingModel.play()
check(pendingModel.isPlaying && pendingModel.player.rate == 0, "with pending seek, player waits (rate \(pendingModel.player.rate))")

// 中途播放失敗時兩個訊號都來：只重試一次，恢復後不留紅字
let callsBeforeFail = wavCalls
if let item = resume.player.currentItem {
    NotificationCenter.default.post(name: .AVPlayerItemFailedToPlayToEndTime, object: item)
    NotificationCenter.default.post(name: .AVPlayerItemFailedToPlayToEndTime, object: item)
}
try? await Task.sleep(nanoseconds: 1_500_000_000)
check(wavCalls == callsBeforeFail + 1, "double failure signal retries once (calls \(wavCalls - callsBeforeFail))")
check(resume.isPlaying && resume.errorMessage == nil, "recovered playback shows no error (\(resume.errorMessage ?? "nil"))")
resume.pause()

// 直播（沒有 duration）重新解析時回到最新進度，不跳回舊秒數
var liveClock = t0
let liveModel = PlayerModel(resolve: { _ in
    Track(id: "l", title: "Live", duration: nil, audioURL: wav, httpHeaders: [:], expiresAt: liveClock.addingTimeInterval(3600))
}, now: { liveClock })
await liveModel.open("https://youtu.be/l")
try? await Task.sleep(nanoseconds: 1_500_000_000)
liveModel.pause()
liveClock = t0.addingTimeInterval(7200)
await liveModel.play()
check(liveModel.elapsed < 0.5, "live re-resolve does not seek back (got \(liveModel.elapsed))")
liveModel.pause()

// MARK: - 需要網路（預設不跑）

if ProcessInfo.processInfo.environment["YT_AUDIO_NETWORK_TEST"] == "1" {
    do {
        let r = try await resolveTrack("https://www.youtube.com/watch?v=jNQXAC9IVRw")
        check(r.id == "jNQXAC9IVRw" && r.title == "Me at the zoo" && r.expiresAt != nil, "network: resolve real video")
    } catch {
        check(false, "network: resolve real video threw \(error)")
    }
    do {
        _ = try await resolveTrack("https://www.youtube.com/watch?v=xxxxxxxxxxx")
        check(false, "network: bad video should throw")
    } catch let ResolveError.ytDlpFailed(line) {
        check(line.contains("ERROR:"), "network: bad video error has ERROR: line (got \(line))")
    } catch {
        check(false, "network: bad video wrong error \(error)")
    }

    // 直播只有影音混合的 HLS，要能解析
    do {
        let lv = try await resolveTrack("https://www.youtube.com/live/4t4AQ15yj1M")
        check(lv.duration == nil, "network: live has no duration")
    } catch {
        check(false, "network: live stream resolves (\(error))")
    }

    // 超過 10 MB 的音訊（3.6 小時）：要能播、能跳轉
    let long = PlayerModel()
    await long.open("https://www.youtube.com/watch?v=B7sncloYevg")
    try? await Task.sleep(nanoseconds: 5_000_000_000)
    check(long.isPlaying && long.errorMessage == nil && (long.player.currentItem?.currentTime().seconds ?? 0) >= 1,
          "network: long video plays (error \(long.errorMessage ?? "nil"))")
    for _ in 0..<4 { long.skip(by: skipForwardSeconds) }
    let target = long.elapsed
    try? await Task.sleep(nanoseconds: 4_000_000_000)
    let afterSkip = long.player.currentItem?.currentTime().seconds ?? 0
    check(long.errorMessage == nil && afterSkip >= target, "network: long video seeks (target \(target), now \(afterSkip))")
    long.pause()

    // 真的串流播放：幾秒後 elapsed 要往前走
    let real = PlayerModel()
    await real.open("https://www.youtube.com/watch?v=jNQXAC9IVRw")
    try? await Task.sleep(nanoseconds: 4_000_000_000)
    check(real.isPlaying && real.elapsed >= 1 && real.errorMessage == nil,
          "network: streams audio (elapsed \(real.elapsed), error \(real.errorMessage ?? "nil"))")
    real.pause()
}

print("\(failures) failures")
exit(failures == 0 ? 0 : 1)
