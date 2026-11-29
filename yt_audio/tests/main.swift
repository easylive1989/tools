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
}

print("\(failures) failures")
exit(failures == 0 ? 0 : 1)
