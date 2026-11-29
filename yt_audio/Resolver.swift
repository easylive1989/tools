// 用 yt-dlp 把 YouTube 影片網址解析成可以直接串流的純音訊網址。
import Foundation

struct Track: Equatable {
    let id: String
    let title: String
    let duration: Double?          // 直播或缺少時為 nil
    let audioURL: URL
    let httpHeaders: [String: String]
    let expiresAt: Date?           // 來自 audioURL 的 expire= 參數
    var isHLS = false              // 直播的 m3u8；其他是一般 https 檔案
}

enum ResolveError: Error, Equatable {
    case notYouTube
    case ytDlpNotFound
    case ytDlpFailed(String)       // stderr 裡最後一行 "ERROR:"，沒有就用最後一行非空 stderr
    case badOutput
    case timedOut                  // yt-dlp 太久沒結束，已被中止
}

extension ResolveError {
    var message: String {
        switch self {
        case .notYouTube:
            return "這不是 YouTube 影片網址"
        case .ytDlpNotFound:
            return "找不到 yt-dlp，請先安裝（brew install yt-dlp）"
        case .ytDlpFailed(let line):
            return "yt-dlp 失敗：\(line)\n可試試 yt-dlp -U 更新"
        case .badOutput:
            return "yt-dlp 回傳的資料看不懂，可試試 yt-dlp -U 更新"
        case .timedOut:
            return "yt-dlp 超過 \(Int(ytDlpTimeout)) 秒沒有回應，請檢查網路後再試"
        }
    }
}

/// 去頭尾空白、補上 https://；不是 YouTube 影片網址就回傳 nil。
func normalizeYouTubeURL(_ input: String) -> String? {
    var s = input.trimmingCharacters(in: .whitespacesAndNewlines)
    if s.isEmpty || s.contains(where: \.isWhitespace) { return nil }
    if !s.lowercased().hasPrefix("http://") && !s.lowercased().hasPrefix("https://") {
        s = "https://" + s
    }
    guard let comps = URLComponents(string: s), var host = comps.host?.lowercased() else { return nil }
    for prefix in ["www.", "m.", "music."] where host.hasPrefix(prefix) {
        host.removeFirst(prefix.count)
    }
    let path = comps.path
    switch host {
    case "youtu.be":
        return path.count > 1 ? s : nil
    case "youtube.com":
        if path == "/watch" {
            let v = comps.queryItems?.first(where: { $0.name == "v" })?.value ?? ""
            return v.isEmpty ? nil : s
        }
        for prefix in ["/shorts/", "/live/", "/embed/"] where path.hasPrefix(prefix) {
            return path.count > prefix.count ? s : nil
        }
        return nil
    default:
        return nil
    }
}

/// 解析 `yt-dlp -j` 的 stdout。
func parseTrack(_ json: Data) throws -> Track {
    guard let obj = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
          let id = obj["id"] as? String,
          let title = obj["title"] as? String,
          let urlString = obj["url"] as? String,
          let url = URL(string: urlString)
    else { throw ResolveError.badOutput }

    let duration = (obj["duration"] as? NSNumber)?.doubleValue
    let headers = obj["http_headers"] as? [String: String] ?? [:]
    // 一般網址在 query（?expire=…），HLS manifest 在路徑（/expire/…/）。
    let pathParts = url.pathComponents
    let pathExpire = pathParts.firstIndex(of: "expire").flatMap { i in
        i + 1 < pathParts.count ? pathParts[i + 1] : nil
    }
    let expire = (URLComponents(url: url, resolvingAgainstBaseURL: false)?
        .queryItems?.first(where: { $0.name == "expire" })?.value ?? pathExpire)
        .flatMap(Double.init)
    let proto = obj["protocol"] as? String ?? ""
    return Track(id: id, title: title, duration: duration, audioURL: url,
                 httpHeaders: headers, expiresAt: expire.map { Date(timeIntervalSince1970: $0) },
                 isHLS: proto.hasPrefix("m3u8") || url.path.hasSuffix(".m3u8"))
}

/// stderr 中最後一行 "ERROR:"；沒有的話取最後一行非空內容。
func lastErrorLine(_ stderr: String) -> String {
    let lines = stderr.split(whereSeparator: \.isNewline)
        .map { $0.trimmingCharacters(in: .whitespaces) }
        .filter { !$0.isEmpty }
    return lines.last(where: { $0.hasPrefix("ERROR:") }) ?? lines.last ?? "未知錯誤"
}

func findYtDlp(searchDirs: [String], isExecutable: (String) -> Bool) -> String? {
    searchDirs.lazy.map { ($0 as NSString).appendingPathComponent("yt-dlp") }.first(where: isExecutable)
}

/// PATH + 常見安裝位置 + 每個 Python.framework 版本的 bin（版本大的先）。
func defaultYtDlpSearchDirs() -> [String] {
    var dirs = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
    dirs += ["/opt/homebrew/bin", "/usr/local/bin", NSHomeDirectory() + "/.local/bin"]
    let pyRoot = "/Library/Frameworks/Python.framework/Versions"
    let versions = (try? FileManager.default.contentsOfDirectory(atPath: pyRoot)) ?? []
    dirs += versions.filter { $0 != "Current" }
        .sorted { $0.compare($1, options: .numeric) == .orderedDescending }
        .map { "\(pyRoot)/\($0)/bin" }
    var seen = Set<String>()
    return dirs.filter { !$0.isEmpty && seen.insert($0).inserted }
}

/// 實際執行 yt-dlp，取得純音訊（優先 m4a）網址。
func resolveTrack(_ input: String) async throws -> Track {
    guard let url = normalizeYouTubeURL(input) else { throw ResolveError.notYouTube }
    guard let ytDlp = findYtDlp(searchDirs: defaultYtDlpSearchDirs(),
                                isExecutable: FileManager.default.isExecutableFile(atPath:))
    else { throw ResolveError.ytDlpNotFound }

    var env = ProcessInfo.processInfo.environment
    env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:" + (env["PATH"] ?? "/usr/bin:/bin")
    let (status, stdout, stderr) = try await runProcess(
        executable: ytDlp,
        arguments: ["--no-playlist", "--no-warnings", "-f", ytDlpFormat, "-j", url],
        environment: env,
        timeout: ytDlpTimeout
    )

    guard status == 0 else {
        throw ResolveError.ytDlpFailed(lastErrorLine(String(decoding: stderr, as: UTF8.self)))
    }
    return try parseTrack(stdout)
}

/// 優先用純音訊 HLS（234 高音質、233 低音質）：AVPlayer 原生串流，長片也能馬上播、快速跳轉。
/// 一般 m4a 是分段式 MP4，AVPlayer 要先掃完整個檔案才能播，長片會等很久，只當備案。
/// 直播只有影音混合的 HLS，沒有純音訊格式，所以最後退回最小的影音格式。
let ytDlpFormat = "234/233/bestaudio[ext=m4a]/bestaudio/worst"
let ytDlpTimeout: TimeInterval = 60

/// 執行外部程式並收集 stdout / stderr；超過 timeout 秒就中止並丟 ResolveError.timedOut。
func runProcess(executable: String, arguments: [String], environment: [String: String]? = nil,
                timeout: TimeInterval) async throws -> (Int32, Data, Data) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    if let environment { process.environment = environment }
    let out = Pipe(), err = Pipe()
    process.standardOutput = out
    process.standardError = err
    process.standardInput = FileHandle.nullDevice

    return try await withCheckedThrowingContinuation { cont in
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try process.run()
            } catch {
                cont.resume(throwing: ResolveError.ytDlpFailed(error.localizedDescription))
                return
            }
            // 逾時就中止；pipe 會因此關閉，下面的讀取也會跟著結束。
            let timedOut = Flag()
            let killer = DispatchWorkItem {
                if process.isRunning {
                    timedOut.set()
                    process.terminate()
                }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)

            // 先把兩個 pipe 讀完再等結束：JSON 有數百 KB，不讀會塞滿 pipe 卡死。
            var errData = Data()
            let group = DispatchGroup()
            group.enter()
            DispatchQueue.global(qos: .utility).async {
                errData = err.fileHandleForReading.readDataToEndOfFile()
                group.leave()
            }
            let outData = out.fileHandleForReading.readDataToEndOfFile()
            group.wait()
            process.waitUntilExit()
            killer.cancel()
            if timedOut.isSet {
                cont.resume(throwing: ResolveError.timedOut)
            } else {
                cont.resume(returning: (process.terminationStatus, outData, errData))
            }
        }
    }
}

/// 跨 thread 設定一次的旗標。
private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func set() { lock.lock(); value = true; lock.unlock() }
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
}
