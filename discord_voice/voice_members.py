# /// script
# requires-python = ">=3.10"
# dependencies = [
#     "discord.py>=2.4",
#     "python-dotenv>=1.0",
# ]
# ///
"""列出 Discord 語音頻道目前的參與者。

.env(放在這個資料夾或目前目錄):
    DISCORD_BOT_TOKEN=...
    DISCORD_VOICE_CHANNEL_ID=...
    DISCORD_VOICE_IGNORE_NAMES=名字1,名字2   # 選填,不列出這些人

用法:
    uv run discord_voice/voice_members.py

Discord 的 REST API 查不到誰在語音頻道裡,語音狀態只會透過 Gateway 推送,
所以程式會用 bot 連上 Gateway、讀完頻道成員就離開。
需要的 intent:guilds + voice_states(都不是 privileged intent)。
成員名稱用 REST fetch_member 取得,因此不必開 Server Members Intent。
"""

import os
import subprocess
import sys
from pathlib import Path

import discord
from dotenv import load_dotenv

load_dotenv(Path(__file__).with_name(".env"))
load_dotenv()  # 也讀目前目錄的 .env(不覆蓋已存在的值)

TOKEN = os.environ.get("DISCORD_BOT_TOKEN")
CHANNEL_ID = os.environ.get("DISCORD_VOICE_CHANNEL_ID")
# 逗號分隔;比對顯示名稱或使用者名稱,不分大小寫
IGNORE_NAMES = {
    n.strip().casefold()
    for n in os.environ.get("DISCORD_VOICE_IGNORE_NAMES", "").split(",")
    if n.strip()
}


class VoiceMemberLister(discord.Client):
    def __init__(self, channel_id: int):
        intents = discord.Intents.none()
        intents.guilds = True
        intents.voice_states = True
        super().__init__(intents=intents)
        self.channel_id = channel_id
        self.exit_code = 0

    async def on_ready(self):
        try:
            await self._list_members()
        except Exception as e:  # noqa: BLE001
            print(f"錯誤:{e}", file=sys.stderr)
            self.exit_code = 1
        finally:
            await self.close()

    async def _list_members(self):
        channel = self.get_channel(self.channel_id)
        if channel is None:
            print(
                f"找不到頻道 {self.channel_id}:確認 ID 正確、bot 已加入該伺服器且看得到這個頻道。",
                file=sys.stderr,
            )
            self.exit_code = 1
            return
        if not isinstance(channel, (discord.VoiceChannel, discord.StageChannel)):
            print(f"頻道 {channel.name} 不是語音頻道({type(channel).__name__})。", file=sys.stderr)
            self.exit_code = 1
            return

        names = []
        states = channel.voice_states  # {user_id: VoiceState}
        for user_id in states:
            member = channel.guild.get_member(user_id)
            if member is None:
                try:
                    member = await channel.guild.fetch_member(user_id)
                except discord.HTTPException:
                    member = None
            if member is None:
                names.append(f"(未知使用者 {user_id})")
                continue
            if {member.display_name.casefold(), member.name.casefold()} & IGNORE_NAMES:
                continue
            names.append(member.display_name)

        text = "\n".join(names)
        if text:
            print(text)
            copy_to_clipboard(text)


def copy_to_clipboard(text: str) -> None:
    """用 macOS 的 pbcopy 複製;頻道沒人時不呼叫,剪貼簿維持原樣。"""
    try:
        subprocess.run(["pbcopy"], input=text, text=True, check=True)
    except (OSError, subprocess.CalledProcessError) as e:
        print(f"複製到剪貼簿失敗:{e}", file=sys.stderr)


def main() -> int:
    if not TOKEN or not CHANNEL_ID:
        print("請在 .env 設定 DISCORD_BOT_TOKEN 與 DISCORD_VOICE_CHANNEL_ID", file=sys.stderr)
        return 2
    try:
        channel_id = int(CHANNEL_ID)
    except ValueError:
        print(f"DISCORD_VOICE_CHANNEL_ID 不是數字:{CHANNEL_ID!r}", file=sys.stderr)
        return 2

    client = VoiceMemberLister(channel_id)
    try:
        client.run(TOKEN, log_handler=None)
    except discord.LoginFailure:
        print("Bot token 無效。", file=sys.stderr)
        return 1
    return client.exit_code


if __name__ == "__main__":
    sys.exit(main())
