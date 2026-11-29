#!/bin/bash

# Required parameters:
# @raycast.schemaVersion 1
# @raycast.title YouTube Audio
# @raycast.mode silent

# Optional parameters:
# @raycast.icon 🎧

# Documentation:
# @raycast.description 在選單列啟動 YouTube 聲音播放器
# @raycast.author wu_paul
# @raycast.authorURL https://raycast.com/wu_paul

export PATH="/opt/homebrew/bin:/usr/local/bin:$HOME/.local/bin:$PATH"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
BINARY="$SCRIPT_DIR/yt_audio_app"
SOURCES=("$SCRIPT_DIR"/*.swift)   # 不含 tests/

# 用 build stamp 綁定「OS 版本 + 原始碼最新 mtime」：任何一項改變就重編。
STAMP_FILE="$BINARY.stamp"
OS_VERSION="$(sw_vers -productVersion 2>/dev/null || echo unknown)"
SOURCE_MTIME="$(stat -f %m "${SOURCES[@]}" 2>/dev/null | sort -n | tail -1)"
EXPECTED_STAMP="${OS_VERSION}|${SOURCE_MTIME}"
CURRENT_STAMP="$(cat "$STAMP_FILE" 2>/dev/null || true)"

SIGN_IDENTITY="Developer ID Application: Cheng Hua Wu (T9UXT366P9)"

if [ ! -f "$BINARY" ] || [ "$CURRENT_STAMP" != "$EXPECTED_STAMP" ]; then
    swiftc -O "${SOURCES[@]}" -o "$BINARY" \
        && codesign --force --sign "$SIGN_IDENTITY" "$BINARY" \
        && printf '%s' "$EXPECTED_STAMP" > "$STAMP_FILE"
fi

# 只允許一個實例
PID_FILE="/tmp/yt_audio_${USER}.pid"
if [ -f "$PID_FILE" ] && kill -0 "$(cat "$PID_FILE")" 2>/dev/null; then
    exit 0
fi

nohup "$BINARY" >/dev/null 2>&1 &
echo $! > "$PID_FILE"
disown
