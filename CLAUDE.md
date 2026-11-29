# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Repository Overview

A collection of independent personal automation tools, mostly Python scripts. Each subdirectory is a self-contained tool. There is no monorepo build system — tools are run directly.

## Shared Utilities (`common/`)

All cross-tool utilities live here. Import from `common.*` rather than duplicating:

- `common/notify.py` — `send_notification()` (macOS terminal-notifier), `send_to_discord(webhook_url, payload)`
- `common/notion.py` — `NotionApi` class wrapping the Notion REST API
- `common/gemini.py` — `GeminiClient(model_name, use_cli)` with `generate(prompt, timeout)` — handles CLI/API switching, PATH augmentation for Homebrew, ANSI stripping, and tenacity retry

Scripts in subdirectories add the repo root to `sys.path` so `from common.X import Y` works:
```python
sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))
```

## translate (隨身翻譯 + 檔案翻譯)

SwiftUI app (`translate/translator.swift`) for selection-based translation, plus a
file-translation button that delegates to `translate/file_translator.py` —
a `uv run` script that translates `.docx` / `.pdf` via the local `gemini` CLI
and writes `<stem>_translated.docx` next to the source.

## cnyes_news (鉅亨網台股新聞 Raycast Script Command)

Raycast Node.js script (`cnyes_news/cnyes_news.js`) that fetches real-time Taiwan stock news from cnYES via public endpoints without requiring any API keys.

## cnyes_extension (鉅亨網台股新聞 Raycast 原生 Extension)

React + TypeScript Raycast Extension (`cnyes_extension/`) with dual-pane List + Detail view, Markdown H1 headers, news summaries, and instant browser opening on Enter.

## urgent_bell (老公急事鈴)

Cloudflare Worker (`urgent_bell/src/worker.js`): a message to a dedicated LINE official account
becomes a Bark push on the iPhone, repeated via a Durable Object alarm until the notification is
tapped (`/ack`), which only stops the reminders (no auto reply to the sender). The full message (text + media downloaded
from LINE) is forwarded to a Discord webhook; media too big for Discord gets a signed `/media/<id>` link. Served at custom domain
`urgent-bell.paul-learning.dev` (`workers_dev = false`). Deployed by `deploy-urgent-bell.yml`
(`wrangler deploy`, then `wrangler secret bulk` from `URGENT_BELL_*` GitHub Secrets).
Setup steps in `urgent_bell/README.md`; tests: `npm test` (node:test, mocked LINE/Bark).

## invoice_ocr (進項發票本機辨識)

`uv run` CLI (`invoice_ocr/invoice_ocr.py`): images/folders → CSV of 營業稅 401 進項 fields.
`uv run invoice_ocr/app.py` serves a drag-and-drop page (`ui.html`) on 127.0.0.1:8765 (stdlib http.server;
`/api/analyze` takes raw image bytes, `/api/check` and `/api/csv` re-run validation on edited records).
E-invoices are read from the left QR code (zxing-cpp); everything else goes through PaddleOCR
PP-OCRv5 on RapidOCR/onnxruntime, then rule-based field extraction in `invoice_fields.py`
(pure functions, tested by `invoice_ocr/tests`). Models download once to `~/.cache/invoice_ocr/`
(sha256-checked); the upstream dict has a stray empty 2nd line that must be dropped.

## discord_voice (語音頻道成員)

`uv run` script (`discord_voice/voice_members.py`) that prints the display names of the people in one
Discord voice channel, one per line, and copies them to the clipboard (`pbcopy`). Reads
`DISCORD_BOT_TOKEN`, `DISCORD_VOICE_CHANNEL_ID`, optional `DISCORD_VOICE_IGNORE_NAMES` from
`discord_voice/.env`. Voice states only come over the Gateway, so it logs in briefly (intents: guilds +
voice_states, no privileged intents) and fetches member names via REST. `voice_members.sh` is the
Raycast Script Command wrapper (adds `~/.local/bin` to PATH for `uv`).

## yt_audio (YouTube 聲音播放器)

Menu-bar-only macOS app (`yt_audio/*.swift`, built with `swiftc` by `yt_audio/yt_audio.sh`, a Raycast Script
Command that rebuilds + codesigns on source change and keeps a single instance). Paste a YouTube URL →
`yt-dlp -j` resolves an audio URL + headers → `AVPlayer` streams it. Format order `234/233` (audio-only HLS —
AVPlayer can't progressively play YouTube's fragmented-MP4 m4a until it has scanned the whole file) → m4a via
`ChunkedLoader.swift` (1 MB Range requests; open-ended ranges get throttled) → `worst` (live streams).
An outdated yt-dlp yields URLs that 403 after the first ~1 MB; the fix is updating yt-dlp. The URL expires (~6h); `PlayerModel`
re-resolves and seeks back when it is stale or fails mid-play. No progress is saved. Tests: `bash yt_audio/run_tests.sh`
(plain `swiftc` runner in `yt_audio/tests/main.swift`; `YT_AUDIO_NETWORK_TEST=1` hits YouTube).

## Read later (not in this repo)

Links shared in the `待讀清單` Discord channel become RSS via the self-hosted RSSHub on oracle-arm
(`~/rsshub`, `rss.paul-learning.dev`): route `/discord/channel/1501760423442251896?key=<ACCESS_KEY>`.
`DISCORD_AUTHORIZATION` in `~/rsshub/.env` is a Discord **user** token — a bot token gets 403
(code 40333) because RSSHub sends a browser User-Agent. The feed 401s when that token is invalidated
(logout / password or 2FA change); refresh it in `.env` and `docker compose up -d --force-recreate rsshub`.

## GitHub Actions

Active workflows (all also support `workflow_dispatch`):

Scheduled:
- `update-eat-later.yml` — polls the eat_later Discord channel, extracts restaurant info via Gemini, writes to Notion (cron: every 2h); commits `eat_later/state.json` back
- `sync-notion-portfolio.yml` — recomputes FIFO cost from the Notion trades table and updates the 收益 / 持股 tables (cron: 08:15 and 20:15 Asia/Taipei)

Tests only (push to `master` / pull request, path-filtered):
- `test-eat-later.yml` — runs `eat_later/tests` when `eat_later/**` or `common/notion.py` changes

Deployed on push to `master` (path-filtered):
- `deploy-urgent-bell.yml` — tests and deploys `urgent_bell` as a Cloudflare Worker (`urgent-bell.paul-learning.dev`)

The stock dashboard moved to a separate repo: <https://github.com/easylive1989/publixia> (`stock.paul-learning.dev`).

Required secrets: `NOTION_SECRET`, `DISCORD_BOT_TOKEN`, `GOOGLE_API_KEY`,
`NOTION_HOLDINGS_DATA_SOURCE_ID`, `NOTION_PROFIT_DATA_SOURCE_ID`,
`NOTION_TRADES_DATA_SOURCE_ID`, `CLOUDFLARE_ACCOUNT_ID`, `CLOUDFLARE_API_TOKEN`, `URGENT_BELL_BARK_KEY`,
`URGENT_BELL_CALLBACK_SECRET`, `URGENT_BELL_DISCORD_WEBHOOK_URL`, `URGENT_BELL_LINE_CHANNEL_ACCESS_TOKEN`,
`URGENT_BELL_LINE_CHANNEL_SECRET`.

## Environment Variables

Scripts read secrets directly from environment (no `.env` loading at root level):

| Variable | Used by |
|---|---|
| `DISCORD_BOT_TOKEN`, `NOTION_SECRET`, `GOOGLE_API_KEY` | `eat_later/eat_later.py` (channel id is hard-coded) |

## Secrets and Sensitive Data

**永遠不要把以下資訊 commit 或 push 到 GitHub**(包含 commit message、code、註解、test fixture、文件範例、log 輸出、任何會進 git history 的地方):

- API token / key(FinMind, OpenAI, Google API, Notion 等)
- Webhook URL(Discord、Slack 等)
- VPS hostname / IP、SSH 私鑰、SSH cert
- 任何 `.env` 檔內容
- 其他憑證、密碼

正確放法:
- 本機開發 → 環境變數或 `.env`(`.env` 已在 `.gitignore`)
- CI / GitHub Actions → GitHub Secrets,workflow 中以 `${{ secrets.X }}` 引用
- VPS → `/opt/<service>/.env`,由 deploy workflow 從 GitHub Secrets 寫入

對話中提到的 secret 也不要再寫進 git history。如果不小心 commit 了,**rotate / 撤銷該 secret**(force-push 不能消除已複製到別處的歷史)。

## macOS Tooling

- Python scripts intended to run from Raycast use `uv run` (auto-installs deps from inline `# /// script` headers)
- `common/gemini.py` always prepends `/opt/homebrew/bin:/usr/local/bin` to PATH so the `gemini` CLI is found in Raycast/cron contexts
- `common/notify.py` requires `terminal-notifier` (`brew install terminal-notifier`)
