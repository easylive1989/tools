# YouTube 聲音播放器（選單列）設計

## 目的

把 YouTube 影片當 podcast 聽：在 macOS 背景執行，只在選單列放一個小圖示，
貼上網址就播聲音。最重要的要求是**極度省資源**（不解碼影片、不開瀏覽器）。

## 目標

- 選單列圖示，點開是一個小面板：
  - 貼上網址的欄位
  - 目前影片標題、進度（已播 / 總長）
  - 播放／暫停、倒退 15 秒、前進 30 秒
  - 速度：1x / 1.25x / 1.5x / 2x
- 接上 macOS「正在播放」與鍵盤／耳機的播放、暫停、前進、倒退
- 背景常駐，不出現在 Dock

## 非目標

- 不做頻道訂閱、自動抓新集數
- 不做播放清單或佇列（一次一支）
- 不記住聽到哪裡：關掉 app 或換一支影片後，進度就不保留
- 不播影片畫面
- 不下載檔案（之後若串流常失敗，再考慮加「下載後播放」當備案）

## 反目標（做到了也算失敗）

- 播放時記憶體明顯高於約 50–80 MB，或 CPU 不是接近 0
- 暫停很久後按播放卻壞掉、要重貼網址

## 限制

- 依賴本機已有的 `yt-dlp`（目前在 `/Library/Frameworks/Python.framework/Versions/3.12/bin/yt-dlp`，
  不在 Homebrew 路徑）。YouTube 改版時需要 `yt-dlp -U`。
- YouTube 的音訊網址約數小時後失效。
- 跟 repo 現有的 `translate/` 一樣：單一 Swift 檔，用 `swiftc` 編譯，不開 Xcode 專案。

## 做法比較

| 做法 | 優點 | 缺點 |
|---|---|---|
| **A. Swift 選單列 + `yt-dlp` 取純音訊網址 + AVPlayer 串流**（選用） | 最省資源；可直接接系統「正在播放」與媒體鍵 | 網址會過期，要自己重新取網址 |
| B. Swift 選單列 + 背景跑 `mpv` | `mpv` 自己處理 `yt-dlp` 與網址過期 | 要另外裝 `mpv`、多一個常駐程式、難接系統播放控制 |
| C. 先用 `yt-dlp` 下載 m4a 再播 | 最穩、可離線 | 要等下載、要清暫存檔 |

使用者選 A。

## 設計（已決定的部分）

- 位置：`yt_audio/`
  - `yt_audio/yt_audio.swift`：整個 app
  - `yt_audio/yt_audio.sh`：啟動腳本，照 `translate/translator_gui.sh` 的方式「原始碼有變才重編 + codesign」，
    並避免重複啟動第二個實例
- App 型態：`NSApplication` + `.accessory`（不進 Dock），`NSStatusItem` + `NSPopover` 內放 SwiftUI 小面板
- 取網址：呼叫 `yt-dlp`，選純音訊格式（優先 m4a / AAC，AVPlayer 可直接播），
  一次拿到影片 id、標題、長度、音訊網址
- 播放：`AVPlayer`，速度用 `rate`
- 網址過期處理：播放失敗或暫停很久後再播放時，重新跑 `yt-dlp` 取新網址，跳回目前的秒數繼續（只記在記憶體裡）
- 系統整合：`MPNowPlayingInfoCenter`（標題、進度）+ `MPRemoteCommandCenter`（播放、暫停、前進 30 秒、倒退 15 秒）

## 留給實作者決定

- 找 `yt-dlp` 的方式（固定路徑清單 + PATH 搜尋）
- `yt-dlp` 的實際參數、是否需要帶 `yt-dlp` 給的 HTTP headers 給 AVPlayer
- 選單列圖示用哪個 SF Symbol
- 錯誤訊息怎麼顯示在面板上
