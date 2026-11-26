#!/bin/bash

# Required parameters:
# @raycast.schemaVersion 1
# @raycast.title 語音頻道成員
# @raycast.mode fullOutput
# @raycast.packageName Discord

# Optional parameters:
# @raycast.icon 🔊

# Documentation:
# @raycast.description 列出 Discord 語音頻道目前的參與者(設定在 discord_voice/.env)
# @raycast.author wu_paul
# @raycast.authorURL https://github.com/easylive1989

# Raycast 的 PATH 不含 Homebrew 與 ~/.local/bin,uv 會找不到
export PATH="/opt/homebrew/bin:/usr/local/bin:$HOME/.local/bin:$PATH"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
exec uv run --quiet "$SCRIPT_DIR/voice_members.py"
