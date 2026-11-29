# yt_audio — YouTube 聲音播放器

在選單列常駐的小播放器：貼上 YouTube 網址，只串流播放聲音，拿來當 podcast 聽。
不解碼影片、不開瀏覽器；播放中實際記憶體約 30–70 MB，CPU 接近 0。

## 需求

- macOS + Xcode command line tools（`swiftc`）
- [`yt-dlp`](https://github.com/yt-dlp/yt-dlp)：會在 PATH、`/opt/homebrew/bin`、`/usr/local/bin`、`~/.local/bin`、
  `/Library/Frameworks/Python.framework/Versions/*/bin` 裡找

## 啟動

```bash
bash yt_audio/yt_audio.sh
```

也可以把 `yt_audio/` 加到 Raycast 的 Script Commands，用「YouTube Audio」啟動。
第一次（或原始碼有改時）會先編譯 `yt_audio_app` 並簽章；已經在跑就不會再開第二個。

## 使用

點選單列的耳機圖示：

- 貼上網址按 Enter（剪貼簿裡是 YouTube 網址時會自動預先填好）
- 進度條可以拖動跳轉；播放／暫停、倒退 15 秒、前進 30 秒、速度 1x / 1.25x / 1.5x / 2x
- 音量滑桿（只影響這個 app，會記住上次的音量）
- 鍵盤或耳機的播放鍵、控制中心的「正在播放」也能控制
- 「結束」關掉 app

一次只播一支，不記住聽到哪裡。YouTube 的音訊網址約 6 小時會過期；暫停很久再播時會自動重新取網址並接著播。

## YouTube 改版、播不了的時候

症狀：短片能播、長片「播放失敗」或一直不出聲，或錯誤訊息提到 HTTP 403。
這幾乎都是 `yt-dlp` 太舊（拿到的網址只能讀開頭約 1 MB），先更新 `yt-dlp`：

```bash
pip install -U yt-dlp   # 用 pip 裝的
brew upgrade yt-dlp     # 用 Homebrew 裝的
```

## 測試

```bash
bash yt_audio/run_tests.sh                            # 不連網
YT_AUDIO_NETWORK_TEST=1 bash yt_audio/run_tests.sh    # 實際呼叫 yt-dlp 並串流播放
```
