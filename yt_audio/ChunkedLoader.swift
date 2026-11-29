// YouTube 的音訊網址拒絕一次超過約 10 MB 的 Range 請求（回 403），AVPlayer 卻會要大範圍，
// 所以超過 10 MB 的影片會「播放失敗」。這裡把網址換成自訂 scheme，由 resource loader
// 用 1 MB 一段的 Range 請求代抓，再交給 AVPlayer。仍是串流，不會先下載整個檔案。
import AVFoundation
import Foundation

let chunkSize: Int64 = 1 << 20          // 1 MB ≈ 128 kbps 音訊一分多鐘
let chunkedScheme = "ytaudio-chunked"

/// "bytes 0-1/210987172" → 210987172；總長未知（"*"）或格式不對 → nil。
func parseContentRangeTotal(_ header: String?) -> Int64? {
    guard let header, let slash = header.lastIndex(of: "/") else { return nil }
    return Int64(header[header.index(after: slash)...].trimmingCharacters(in: .whitespaces))
}

/// 從 offset 開始、最多 chunkSize 位元組、不超過 end（含）的範圍。
func chunkRange(offset: Int64, end: Int64, chunkSize: Int64) -> ClosedRange<Int64> {
    offset...min(end, offset + chunkSize - 1)
}

/// 一般 https 檔案（非 HLS）才需要分段抓。
func needsChunkedLoading(_ track: Track) -> Bool {
    !track.isHLS && ["http", "https"].contains(track.audioURL.scheme?.lowercased() ?? "")
}

/// 送出一個 Range 請求；測試可以換成假的。
typealias ChunkTransport = @Sendable (URLRequest) async throws -> (Data, URLResponse)

struct ChunkFetchError: LocalizedError {
    let status: Int
    var errorDescription: String? {
        guard status == 403 else { return "YouTube 回應 HTTP \(status)" }
        // 網址過期時會自動重新解析一次；重新解析後還是 403，幾乎都是 yt-dlp 太舊拿到的網址只能讀開頭。
        return "YouTube 拒絕讀取音訊（HTTP 403）。通常是 yt-dlp 太舊，請更新：pip install -U yt-dlp"
    }
}

final class ChunkedResourceLoader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    let queue = DispatchQueue(label: "yt_audio.chunked-loader")
    private let realURL: URL
    private let headers: [String: String]
    private let session: URLSession
    private let transport: ChunkTransport?
    private let lock = NSLock()
    private var totalLength: Int64?

    /// 抓資料失敗時呼叫。AVPlayer 遇到 loader 的資料錯誤常常只會重試、一直等，不會讓 item 失敗，
    /// 所以要自己通知 PlayerModel。
    var onError: (@Sendable (Error) -> Void)?

    init(url: URL, headers: [String: String], transport: ChunkTransport? = nil) {
        realURL = url
        self.headers = headers
        self.transport = transport
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        session = URLSession(configuration: config)
    }

    deinit { session.invalidateAndCancel() }

    /// 給 AVURLAsset 用的網址：scheme 換成自訂的，AVPlayer 才會來問這個 loader。
    var assetURL: URL {
        var c = URLComponents(url: realURL, resolvingAgainstBaseURL: false)!
        c.scheme = chunkedScheme
        return c.url!
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                        shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest) -> Bool {
        Task { await self.serve(loadingRequest) }
        return true
    }

    private func serve(_ request: AVAssetResourceLoadingRequest) async {
        do {
            let total = try await knownTotalLength()
            if let info = request.contentInformationRequest {
                info.contentType = AVFileType.m4a.rawValue
                info.contentLength = total
                info.isByteRangeAccessSupported = true
            }
            if let data = request.dataRequest {
                var offset = data.requestedOffset
                let end = data.requestsAllDataToEndOfResource
                    ? total - 1
                    : min(total - 1, data.requestedOffset + Int64(data.requestedLength) - 1)
                // 一段一段抓；AVPlayer 緩衝夠了會取消這個請求，就停下來，不會把整個檔案抓完。
                while offset <= end {
                    if request.isCancelled { return }
                    let bytes = try await fetch(chunkRange(offset: offset, end: end, chunkSize: chunkSize))
                    if request.isCancelled { return }
                    if bytes.isEmpty { break }
                    data.respond(with: bytes)
                    offset += Int64(bytes.count)
                }
            }
            request.finishLoading()
        } catch {
            guard !request.isCancelled else { return }
            request.finishLoading(with: error)
            onError?(error)
        }
    }

    private func knownTotalLength() async throws -> Int64 {
        if let cached = lock.withLock({ totalLength }) { return cached }
        _ = try await fetch(0...1)
        guard let total = lock.withLock({ totalLength }) else { throw ChunkFetchError(status: -1) }
        return total
    }

    private func fetch(_ range: ClosedRange<Int64>) async throws -> Data {
        var req = URLRequest(url: realURL)
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        req.setValue("bytes=\(range.lowerBound)-\(range.upperBound)", forHTTPHeaderField: "Range")
        let (data, response) = try await (transport ?? session.data(for:))(req)
        guard let http = response as? HTTPURLResponse, http.statusCode == 206 || http.statusCode == 200 else {
            throw ChunkFetchError(status: (response as? HTTPURLResponse)?.statusCode ?? -1)
        }
        if let total = parseContentRangeTotal(http.value(forHTTPHeaderField: "Content-Range")) {
            lock.withLock { totalLength = total }
        }
        return data
    }
}
