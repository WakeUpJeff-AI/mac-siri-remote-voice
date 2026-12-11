#!/bin/bash
# Installs (or updates) the Siri Remote Voice capture helper as a LaunchDaemon.
# Run as yourself; it asks for your admin password once via sudo.
#   scripts/install-helper.sh [path-to-srv-helper]
# The app does the same from 设置 › 状态 › 后台服务 › 安装; this script is the Terminal way.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
# Default helper: the one next to this script (inside the app bundle), else the one build.sh made.
if [ -n "${1:-}" ]; then SRC="$1"
elif [ -x "$HERE/srv-helper" ]; then SRC="$HERE/srv-helper"
else SRC="$HERE/../build/srv-helper"; fi
LABEL="io.github.wakeupjeff-ai.siri-remote-voice.helper"
DEST="/Library/PrivilegedHelperTools/$LABEL"
PLIST="/Library/LaunchDaemons/$LABEL.plist"
USER_UID="$(id -u)"
[ "$USER_UID" != 0 ] || { echo "请以普通用户身份运行（不要用 sudo 运行本脚本）"; exit 1; }
[ -x "$SRC" ] || { echo "找不到 ${SRC}，先运行 ./build.sh"; exit 1; }

TMP_PLIST="$(mktemp -t srvhelper)"
cat > "$TMP_PLIST" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key><string>$LABEL</string>
    <key>ProgramArguments</key>
    <array><string>$DEST</string><string>--allow-uid</string><string>$USER_UID</string></array>
    <key>RunAtLoad</key><true/>
    <key>KeepAlive</key><true/>
    <key>ProcessType</key><string>Adaptive</string>
    <key>StandardErrorPath</key><string>/var/log/mac-siri-remote-voice-helper.log</string>
</dict>
</plist>
PLIST

echo "安装后台抓包服务，需要输入管理员密码："
sudo launchctl bootout system "$PLIST" 2>/dev/null || true
sudo mkdir -p /Library/PrivilegedHelperTools
sudo install -m 755 -o root -g wheel "$SRC" "$DEST"
sudo install -m 644 -o root -g wheel "$TMP_PLIST" "$PLIST"
rm -f "$TMP_PLIST"
sudo launchctl bootstrap system "$PLIST"
sleep 1
if [ -S /var/run/mac-siri-remote-voice.sock ]; then
    echo "✅ 后台服务已安装并在运行。日志：/var/log/mac-siri-remote-voice-helper.log"
else
    echo "⚠️ 服务没有启动，查看日志：sudo tail /var/log/mac-siri-remote-voice-helper.log"
    exit 1
fi
