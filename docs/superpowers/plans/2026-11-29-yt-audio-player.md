# YouTube 聲音播放器（選單列）Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 一個在背景常駐、只有選單列圖示的 macOS app：貼上 YouTube 網址，只串流播放聲音。

**Architecture:** `yt-dlp -j` 解析出純音訊（m4a）網址與 HTTP headers，交給 `AVPlayer` 串流。
`PlayerModel` 管播放狀態與「網址過期就重新解析、跳回原秒數」；`App.swift` 是 `NSStatusItem` + `NSPopover`
裡的 SwiftUI 面板；`NowPlaying.swift` 接 macOS「正在播放」與媒體鍵。多個 `.swift` 檔用 `swiftc` 直接編，不開 Xcode 專案。

**Tech Stack:** Swift 6.2 toolchain（Swift 5 語言模式，`swiftc` 預設）、AppKit、SwiftUI、AVFoundation、MediaPlayer、`yt-dlp` 2026.03.17

**Spec:** `docs/superpowers/specs/2026-11-29-yt-audio-player-design.md`

## Global Constraints

- 只播聲音，不解碼影片、不用 WebView／瀏覽器。播放中記憶體目標約 50–80 MB 以內、CPU 接近 0。
- 不在 Dock 出現：`NSApp.setActivationPolicy(.accessory)`。
- 一次一支影片，不做佇列、不做訂閱、不下載檔案。
- **不把進度存到硬碟**：沒有任何進度檔；重新解析網址時用的秒數只存在記憶體。
- 倒退 **15 秒**、前進 **30 秒**；速度選項 **1x / 1.25x / 1.5x / 2x**。
- 不新增任何第三方相依套件（只用系統 framework + 本機 `yt-dlp`）。
- 編譯方式跟 `translate/translator_gui.sh` 一樣：`swiftc` → `codesign --sign "Developer ID Application: Cheng Hua Wu (T9UXT366P9)"`，
  用 stamp 檔（`OS 版本|原始碼 mtime`）判斷要不要重編。編出來的 binary 不進 git。
- UI 文字用繁體中文。

## 已驗證的事實（規劃時實測過）

- `yt-dlp --no-playlist -f "bestaudio[ext=m4a]/bestaudio" -j <url>` 在本機可用，stdout 是一個 JSON，
  有 `id`、`title`、`duration`（秒，數字）、`url`、`http_headers`（字典）。stderr 會有「版本太舊」與「沒有 JS runtime」
  的 WARNING，**不影響結果，只解析 stdout**。
- 音訊網址的 query 有 `expire=<unix 秒>`，大約是解析後 6 小時。
- `AVURLAsset(url:, options: ["AVURLAssetHTTPHeaderFieldsKey": http_headers])` + `AVPlayer` 可直接串流播放這個網址。
- 本機 `yt-dlp` 在 `/Library/Frameworks/Python.framework/Versions/3.12/bin/yt-dlp`；`Versions/Current` 指向 3.13，**不是** 3.12，
  所以要列舉 `Versions/*/bin`，不能只看 `Current`。

## Review Focus

1. **貼了不是 YouTube 的東西（空白、一般文字、其他網站）** → 面板顯示錯誤，正在播的影片不受影響、不呼叫 `yt-dlp`。（Task 2 測試）
2. **各種 YouTube 網址形式**：`youtu.be/ID`、`m.youtube.com`、`/shorts/ID`、`/live/ID`、帶 `&list=...`、帶 `&t=120s`、前後有空白 → 都能播單支影片。（Task 1 測試）
3. **找不到 `yt-dlp` 或 `yt-dlp` 失敗（YouTube 改版、私人影片、地區限制）** → 錯誤訊息要看得出原因（帶 `yt-dlp` stderr 最後一行 `ERROR:`），並提示 `yt-dlp -U`。（Task 1 測試）
4. **暫停超過網址期限後再按播放** → 自動重新解析並跳回暫停時的秒數，不用重貼。（Task 2 測試）
5. **直播或沒有長度的影片**（`duration` 缺少或是 null）→ 能解析、能播，面板只顯示已播時間。（Task 1、Task 2 測試）

---

## File Structure

| 檔案 | 責任 |
|---|---|
| `yt_audio/Resolver.swift` | `Track` 型別、網址判斷、解析 `yt-dlp` JSON、找 `yt-dlp`、執行 `yt-dlp` |
| `yt_audio/PlayerModel.swift` | `AVPlayer` 包裝、播放狀態、網址過期重新解析、時間格式化 |
| `yt_audio/NowPlaying.swift` | `MPNowPlayingInfoCenter` + `MPRemoteCommandCenter` |
| `yt_audio/App.swift` | `@main`、選單列圖示、popover、SwiftUI 面板 |
| `yt_audio/tests/main.swift` | 不靠 XCTest 的小測試程式（`check()` + 失敗就 `exit(1)`） |
| `yt_audio/run_tests.sh` | 編譯 `Resolver.swift PlayerModel.swift tests/main.swift` 並執行 |
| `yt_audio/yt_audio.sh` | 啟動腳本（Raycast Script Command 格式），必要時重編、只允許一個實例 |
| `yt_audio/README.md` | 安裝需求、怎麼啟動、`yt-dlp -U` |

測試不編 `App.swift`（它有 `@main`）和 `NowPlaying.swift`（只靠手動驗證）。

---

### Task 1: Resolver（yt-dlp 解析）

**Files:**
- Create: `yt_audio/Resolver.swift`
- Create: `yt_audio/tests/main.swift`
- Create: `yt_audio/run_tests.sh`
- Modify: `.gitignore`（加 `yt_audio/yt_audio_app`、`yt_audio/yt_audio_app.stamp`）

**Interfaces:**
- Produces:
  ```swift
  struct Track: Equatable {
      let id: String
      let title: String
      let duration: Double?          // 直播或缺少時為 nil
      let audioURL: URL
      let httpHeaders: [String: String]
      let expiresAt: Date?           // 來自 audioURL 的 expire= 參數
  }
  enum ResolveError: Error, Equatable {
      case notYouTube                // 輸入不是 YouTube 影片網址
      case ytDlpNotFound
      case ytDlpFailed(String)       // stderr 裡最後一行 "ERROR:"，沒有就用最後一行非空 stderr
      case badOutput                 // stdout 不是預期的 JSON
  }
  extension ResolveError { var message: String { get } }   // 給 UI 的繁中訊息
  func normalizeYouTubeURL(_ input: String) -> String?     // 回傳去頭尾空白後的網址；不是 YouTube 影片就 nil
  func parseTrack(_ json: Data) throws -> Track            // 失敗丟 ResolveError.badOutput
  func lastErrorLine(_ stderr: String) -> String
  func findYtDlp(searchDirs: [String], isExecutable: (String) -> Bool) -> String?
  func defaultYtDlpSearchDirs() -> [String]
  func resolveTrack(_ input: String) async throws -> Track // 實際跑 yt-dlp
  ```

- [ ] **Step 1: 建立測試程式骨架與第一批失敗測試**

  `tests/main.swift`：`var failures = 0`；`func check(_ ok: Bool, _ name: String)` 失敗時印 `FAIL: name` 並 `failures += 1`；
  檔尾印 `N failures` 並 `exit(failures == 0 ? 0 : 1)`。測試：

  ```swift
  // normalizeYouTubeURL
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

  // parseTrack
  let full = #"{"id":"jNQXAC9IVRw","title":"Me at the zoo","duration":19,"url":"https://rr4.googlevideo.com/videoplayback?expire=1795957326&x=1","http_headers":{"User-Agent":"UA"}}"#
  let t = try! parseTrack(Data(full.utf8))
  check(t.id == "jNQXAC9IVRw" && t.title == "Me at the zoo" && t.duration == 19, "parse basic fields")
  check(t.httpHeaders == ["User-Agent": "UA"], "parse headers")
  check(t.expiresAt == Date(timeIntervalSince1970: 1795957326), "parse expire")
  let live = #"{"id":"x","title":"Live","duration":null,"url":"https://a.googlevideo.com/v"}"#
  let l = try! parseTrack(Data(live.utf8))
  check(l.duration == nil && l.expiresAt == nil && l.httpHeaders.isEmpty, "live: no duration/expire/headers")
  check((try? parseTrack(Data("not json".utf8))) == nil, "garbage throws")
  check((try? parseTrack(Data(#"{"id":"x","title":"t"}"#.utf8))) == nil, "missing url throws")

  // lastErrorLine
  let se = "WARNING: old version\nERROR: [youtube] abc: Private video\n"
  check(lastErrorLine(se) == "ERROR: [youtube] abc: Private video", "pick ERROR line")
  check(lastErrorLine("WARNING: a\nsomething broke\n\n") == "something broke", "fallback last non-empty")

  // findYtDlp
  check(findYtDlp(searchDirs: ["/a", "/b"], isExecutable: { $0 == "/b/yt-dlp" }) == "/b/yt-dlp", "find in second dir")
  check(findYtDlp(searchDirs: ["/a"], isExecutable: { _ in false }) == nil, "not found")
  check(defaultYtDlpSearchDirs().contains("/opt/homebrew/bin"), "default dirs include homebrew")
  ```

  `run_tests.sh`（`#!/bin/bash`、`set -e`、`cd "$(dirname "$0")"`）：
  `swiftc Resolver.swift PlayerModel.swift tests/main.swift -o "$TMPDIR/yt_audio_tests" && "$TMPDIR/yt_audio_tests"`。
  Task 1 時 `PlayerModel.swift` 還不存在：腳本只編存在的檔案（用 `ls Resolver.swift PlayerModel.swift 2>/dev/null`）。

- [ ] **Step 2: 跑測試，確認失敗**

  Run: `bash yt_audio/run_tests.sh`
  Expected: 編譯失敗，`cannot find 'normalizeYouTubeURL' in scope`

- [ ] **Step 3: 實作 `Resolver.swift`**

  - `normalizeYouTubeURL`：trim；沒有 scheme 就補 `https://`；用 `URLComponents`；host 去掉 `www.`／`m.`／`music.` 後必須是
    `youtube.com` 或 `youtu.be`；`youtu.be` 要有非空 path；`youtube.com` 要嘛 path 是 `/watch` 且有 `v`，要嘛 path 以
    `/shorts/`、`/live/`、`/embed/` 開頭且後面有 ID。回傳補完 scheme 的字串（不改 query）。
  - `parseTrack`：`JSONSerialization`；`id`、`title`、`url` 必須是字串，否則 `badOutput`；`duration` 接受 `Int` 或 `Double`，其他當 nil；
    `expiresAt` 從 `url` 的 `expire` query 轉 `Double`。
  - `defaultYtDlpSearchDirs()`：`PATH` 各段 + `/opt/homebrew/bin`、`/usr/local/bin`、`~/.local/bin`
    + `/Library/Frameworks/Python.framework/Versions/*/bin`（用 `FileManager.contentsOfDirectory` 列舉，版本號大的先），去重。
  - `resolveTrack`：`normalizeYouTubeURL` 失敗丟 `notYouTube`；`findYtDlp(searchDirs: defaultYtDlpSearchDirs(), isExecutable: FileManager.default.isExecutableFile)`
    找不到丟 `ytDlpNotFound`；用 `Process` 跑
    `[--no-playlist, --no-warnings, -f, "bestaudio[ext=m4a]/bestaudio", -j, url]`，`environment` 的 PATH 前面加 `/opt/homebrew/bin:/usr/local/bin`；
    stdout、stderr 各用一個 `Pipe`，**在等 process 結束前就把 stdout 讀完**（JSON 有數百 KB，會塞滿 pipe 造成卡死）；
    用 `withCheckedThrowingContinuation` + `terminationHandler` 包成 async，在背景 queue 讀 pipe。exit code 非 0 → `ytDlpFailed(lastErrorLine(stderr))`。
  - `ResolveError.message`：`notYouTube` →「這不是 YouTube 影片網址」；`ytDlpNotFound` →「找不到 yt-dlp，請先安裝（brew install yt-dlp）」；
    `ytDlpFailed(l)` →「yt-dlp 失敗：\(l)\n可試試 yt-dlp -U 更新」；`badOutput` →「yt-dlp 回傳的資料看不懂，可試試 yt-dlp -U 更新」。

- [ ] **Step 4: 跑測試，確認通過**

  Run: `bash yt_audio/run_tests.sh`
  Expected: `0 failures`，exit 0

- [ ] **Step 5: 加一個需要網路的測試（預設不跑）**

  在 `tests/main.swift` 加：環境變數 `YT_AUDIO_NETWORK_TEST=1` 時才
  `let r = try await resolveTrack("https://www.youtube.com/watch?v=jNQXAC9IVRw")`，檢查 `r.id == "jNQXAC9IVRw"`、`r.title == "Me at the zoo"`、`r.expiresAt != nil`；
  另外檢查 `resolveTrack("https://www.youtube.com/watch?v=xxxxxxxxxxx")` 丟出 `ytDlpFailed`，且訊息含 `ERROR:`。

  Run: `YT_AUDIO_NETWORK_TEST=1 bash yt_audio/run_tests.sh`
  Expected: `0 failures`

- [ ] **Step 6: Commit**

  ```bash
  git add yt_audio/Resolver.swift yt_audio/tests/main.swift yt_audio/run_tests.sh .gitignore
  git commit -m "feat(yt_audio): 用 yt-dlp 解析 YouTube 純音訊網址"
  ```

---

### Task 2: PlayerModel（播放狀態與網址過期）

**Files:**
- Create: `yt_audio/PlayerModel.swift`
- Modify: `yt_audio/tests/main.swift`

**Interfaces:**
- Consumes: Task 1 的 `Track`、`ResolveError`（含 `.message`）、`normalizeYouTubeURL`、`resolveTrack`
- Produces:
  ```swift
  let playbackRates: [Float] = [1.0, 1.25, 1.5, 2.0]
  let skipBackSeconds: Double = 15
  let skipForwardSeconds: Double = 30
  func formatTime(_ seconds: Double) -> String              // 59 → "0:59"、3723 → "1:02:03"、NaN/負數 → "0:00"
  func shouldRefresh(expiresAt: Date?, resolvedAt: Date, now: Date) -> Bool
  @MainActor final class PlayerModel: ObservableObject {
      @Published private(set) var title: String?
      @Published private(set) var elapsed: Double            // 秒
      @Published private(set) var duration: Double?
      @Published private(set) var isPlaying: Bool
      @Published private(set) var isLoading: Bool
      @Published private(set) var errorMessage: String?
      @Published private(set) var rate: Float               // 預設 1.0
      var onStateChange: (() -> Void)?                       // 標題、播放／暫停、速度、跳轉時呼叫（給 NowPlaying）
      init(resolve: @escaping (String) async throws -> Track = resolveTrack, now: @escaping () -> Date = Date.init)
      func open(_ input: String) async                       // 解析並開始播放
      func togglePlayPause() async
      func play() async
      func pause()
      func skip(by seconds: Double)
      func setRate(_ rate: Float)
  }
  ```

- [ ] **Step 1: 寫失敗測試**

  ```swift
  check(formatTime(59) == "0:59" && formatTime(605) == "10:05" && formatTime(3723) == "1:02:03", "formatTime")
  check(formatTime(.nan) == "0:00" && formatTime(-3) == "0:00", "formatTime bad input")

  let t0 = Date(timeIntervalSince1970: 1_000_000)
  check(!shouldRefresh(expiresAt: t0.addingTimeInterval(3600), resolvedAt: t0, now: t0), "fresh url")
  check(shouldRefresh(expiresAt: t0.addingTimeInterval(3600), resolvedAt: t0, now: t0.addingTimeInterval(3600 - 299)), "within 5 min of expire")
  check(!shouldRefresh(expiresAt: nil, resolvedAt: t0, now: t0.addingTimeInterval(3 * 3600 - 1)), "no expire, < 3h")
  check(shouldRefresh(expiresAt: nil, resolvedAt: t0, now: t0.addingTimeInterval(3 * 3600)), "no expire, >= 3h")

  // 用假的 resolver，不碰網路
  func fakeTrack(_ expire: Date?) -> Track {
      Track(id: "abc", title: "Episode", duration: nil, audioURL: URL(string: "https://example.invalid/a.m4a")!,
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

  let failing = PlayerModel(resolve: { _ in throw ResolveError.ytDlpFailed("ERROR: Private video") })
  await failing.open("https://youtu.be/abc")
  check(failing.errorMessage?.contains("Private video") == true && failing.title == nil && !failing.isLoading, "resolver error shown")
  ```

  `tests/main.swift` 是 top-level code，可以直接 `await`。

- [ ] **Step 2: 跑測試，確認失敗**

  Run: `bash yt_audio/run_tests.sh`
  Expected: 編譯失敗，`cannot find 'PlayerModel' in scope`

- [ ] **Step 3: 實作 `PlayerModel.swift`**

  - `shouldRefresh`：有 `expiresAt` → `now >= expiresAt - 300`；沒有 → `now >= resolvedAt + 3*3600`。
  - 內部存 `player: AVPlayer`、`currentInput: String?`（normalize 後的網址）、`track: Track?`、`resolvedAt: Date`。
  - `open`：先 `normalizeYouTubeURL`，nil 就設 `errorMessage = ResolveError.notYouTube.message` 後 return，**不動目前的播放**；
    `isLoading = true` → `resolve` → 失敗設 `errorMessage`（`ResolveError` 用 `.message`，其他用 `localizedDescription`）→ 成功就換 item、從 0 播。
    `isLoading` 時重複呼叫 `open` 直接 return。
  - 換 item：`AVURLAsset(url:, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])`；`player.replaceCurrentItem`；
    `player.defaultRate = rate`，`play()` 用這個速度。
  - `play()`：如果 `shouldRefresh(...)`，記下 `player.currentTime()`，重新 `resolve(currentInput)`，換 item 後 `seek(to:)` 回該秒數再播。
  - 播放失敗：觀察 `AVPlayerItem.status == .failed` 與 `.AVPlayerItemFailedToPlayToEndTime`。**只有這個 item 曾經
    `readyToPlay` 過**（代表網址本來能用、中途過期或斷線），才自動「重新解析 + 跳回目前秒數」**一次**；
    從沒 ready 過的 item 失敗、或重試後又失敗，就停下並顯示錯誤（避免無限重試）。
    這也讓 Step 1 用 `example.invalid` 假網址的測試不會被背景重試多算 `calls`。
  - `elapsed`：`addPeriodicTimeObserver` 間隔 **1 秒**（不要更密，省 CPU）。
  - `skip(by:)`：clamp 到 `0...duration`（duration nil 就只 clamp 下限），之後呼叫 `onStateChange`。
  - `setRate`：設 `rate`、`player.defaultRate`，正在播就同時設 `player.rate`。
  - 播完（`.AVPlayerItemDidPlayToEndTime`）→ `isPlaying = false`。

- [ ] **Step 4: 跑測試，確認通過**

  Run: `bash yt_audio/run_tests.sh`
  Expected: `0 failures`

- [ ] **Step 5: Commit**

  ```bash
  git add yt_audio/PlayerModel.swift yt_audio/tests/main.swift
  git commit -m "feat(yt_audio): AVPlayer 播放狀態，網址過期自動重新解析"
  ```

---

### Task 3: 選單列 App + 啟動腳本（第一個能用的版本）

**Files:**
- Create: `yt_audio/App.swift`
- Create: `yt_audio/yt_audio.sh`
- Create: `yt_audio/README.md`
- Modify: `CLAUDE.md`（加一節 `## yt_audio (YouTube 聲音播放器)`）

**Interfaces:**
- Consumes: Task 2 的 `PlayerModel`、`playbackRates`、`skipBackSeconds`、`skipForwardSeconds`、`formatTime`
- Produces: `@main enum YTAudioApp`；`AppDelegate` 持有 `let model: PlayerModel`（Task 4 用它建 `NowPlaying`）

- [ ] **Step 1: 實作 `App.swift`**

  - `@main enum YTAudioApp { static func main() }`：建 `NSApplication.shared`，`setActivationPolicy(.accessory)`，設 delegate，`run()`。
  - `AppDelegate`：`NSStatusItem`（`variableLength`），圖示 SF Symbol `headphones`，播放中換成 `headphones.circle.fill`；
    點圖示開關 `NSPopover`（`behavior = .transient`），內容是 `NSHostingController(rootView: PanelView(model:))`。
  - `PanelView`（寬 320）：
    ```
    [ 貼上 YouTube 網址…            ] [播放]
    Me at the zoo                       ← 沒影片時顯示「尚未播放」
    0:12 / 0:19                         ← 沒 duration 時只顯示 0:12
    [⏪15]  [▶︎/⏸]  [30⏩]     [1x|1.25x|1.5x|2x]
    錯誤訊息（紅字，可多行）
    ─────
    [結束]
    ```
    文字欄位按 Enter 或按「播放」都呼叫 `model.open`；`isLoading` 時按鈕換成 `ProgressView` 並 disable；
    速度用 `Picker(.segmented)` 綁 `playbackRates`；「結束」呼叫 `NSApp.terminate`。
  - 打開 popover 時，若文字欄位是空的且剪貼簿內容 `normalizeYouTubeURL` 不是 nil，就預先填入（只填，不自動播）。

- [ ] **Step 2: 寫 `yt_audio.sh`**

  照 `translate/translator_gui.sh`：Raycast header（`@raycast.title YouTube Audio`、`@raycast.mode silent`、`@raycast.icon 🎧`），
  PATH 加 `/opt/homebrew/bin:/usr/local/bin:$HOME/.local/bin`；stamp 用 `OS 版本|三個 .swift 檔裡最大的 mtime`（Task 4 之後是四個：用 `*.swift` 不含 `tests/`）；
  `swiftc -O App.swift Resolver.swift PlayerModel.swift [NowPlaying.swift] -o yt_audio_app` + codesign。
  單一實例：`/tmp/yt_audio_${USER}.pid`，若 PID 還活著就 `exit 0`；否則 `nohup ./yt_audio_app >/dev/null 2>&1 &`，寫入 PID。

- [ ] **Step 3: 編譯並啟動**

  Run: `bash yt_audio/yt_audio.sh && sleep 2 && pgrep -fl yt_audio_app`
  Expected: 看到一個 `yt_audio_app` 行程；選單列出現耳機圖示；Dock 沒有圖示。再跑一次 `yt_audio.sh`，`pgrep` 仍只有一個。

- [ ] **Step 4: 手動驗證播放**

  在面板貼 `https://www.youtube.com/watch?v=jNQXAC9IVRw` 按 Enter：有聲音、標題「Me at the zoo」、時間每秒更新；
  播放／暫停、倒退 15、前進 30、速度切換都有反應；貼 `hello` 顯示「這不是 YouTube 影片網址」且原本的播放不中斷。

- [ ] **Step 5: 量資源**

  貼一支長的影片播 1 分鐘後：
  Run: `ps -o rss=,%cpu= -p $(pgrep yt_audio_app)`
  Expected: RSS 約 80000 KB（80 MB）以內，%CPU 接近 0（< 2）。超過就記下數字回報，不要自行加功能。

- [ ] **Step 6: 寫 README 與 CLAUDE.md**

  README：需求（`yt-dlp`）、啟動（Raycast 或 `bash yt_audio/yt_audio.sh`）、YouTube 改版時 `yt-dlp -U`（pip 安裝的用 `pip install -U yt-dlp`）、
  不記住進度、一次一支。CLAUDE.md 加 3–4 行，格式跟其他工具一節相同。

- [ ] **Step 7: Commit**

  ```bash
  git add yt_audio/App.swift yt_audio/yt_audio.sh yt_audio/README.md CLAUDE.md
  git commit -m "feat(yt_audio): 選單列面板與啟動腳本"
  ```

---

### Task 4: 「正在播放」與媒體鍵

**Files:**
- Create: `yt_audio/NowPlaying.swift`
- Modify: `yt_audio/App.swift`（在 `applicationDidFinishLaunching` 建 `NowPlaying(model: model)` 並持有它）
- Modify: `yt_audio/yt_audio.sh`（若 Step 2 沒用 `*.swift`，補上 `NowPlaying.swift`）

**Interfaces:**
- Consumes: Task 2 的 `PlayerModel`（`title`、`elapsed`、`duration`、`isPlaying`、`rate`、`onStateChange`、`play()`、`pause()`、`togglePlayPause()`、`skip(by:)`、`setRate(_:)`）
- Produces: `@MainActor final class NowPlaying { init(model: PlayerModel) }`

- [ ] **Step 1: 實作 `NowPlaying.swift`**

  - 設 `model.onStateChange`，每次被呼叫就更新 `MPNowPlayingInfoCenter.default().nowPlayingInfo`：
    `MPMediaItemPropertyTitle`、`MPNowPlayingInfoPropertyElapsedPlaybackTime`、`MPMediaItemPropertyPlaybackDuration`（有才放）、
    `MPNowPlayingInfoPropertyPlaybackRate`（暫停時 0）；並設 `playbackState = .playing / .paused`。
    系統會用 rate 自己推算時間，**不要每秒更新**。
  - `MPRemoteCommandCenter`：`playCommand`、`pauseCommand`、`togglePlayPauseCommand`、
    `skipForwardCommand`（`preferredIntervals = [30]`）、`skipBackwardCommand`（`[15]`）、
    `changePlaybackRateCommand`（`supportedPlaybackRates = playbackRates`）都接到 model；其他 command 設 `isEnabled = false`。

- [ ] **Step 2: 重新啟動並手動驗證**

  先 `pkill yt_audio_app`，再 `bash yt_audio/yt_audio.sh`，播一支影片。
  Expected: 控制中心的「正在播放」顯示影片標題與進度；鍵盤播放／暫停鍵、耳機按鍵能暫停與繼續；
  在控制中心按前進／倒退分別跳 30 秒／15 秒；面板上的狀態跟著同步。

- [ ] **Step 3: 跑回歸測試**

  Run: `bash yt_audio/run_tests.sh`
  Expected: `0 failures`

- [ ] **Step 4: Commit**

  ```bash
  git add yt_audio/NowPlaying.swift yt_audio/App.swift yt_audio/yt_audio.sh
  git commit -m "feat(yt_audio): 接上 macOS 正在播放與媒體鍵"
  ```
