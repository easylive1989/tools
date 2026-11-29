#!/bin/bash
# 編譯並執行 yt_audio 的測試（不含 App.swift / NowPlaying.swift）。
set -e
cd "$(dirname "$0")"
SOURCES=$(ls Resolver.swift PlayerModel.swift ChunkedLoader.swift 2>/dev/null || true)
OUT="${TMPDIR:-/tmp}/yt_audio_tests"
swiftc $SOURCES tests/main.swift -o "$OUT"
"$OUT"
