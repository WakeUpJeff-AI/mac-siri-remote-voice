#!/bin/bash
# Removes the capture helper. Stopping it restores Bluetooth debug settings.
set -uo pipefail
LABEL="io.github.wakeupjeff-ai.siri-remote-voice.helper"
PLIST="/Library/LaunchDaemons/$LABEL.plist"
echo "卸载后台抓包服务，需要输入管理员密码："
sudo launchctl bootout system "$PLIST" 2>/dev/null
sudo rm -f "$PLIST" "/Library/PrivilegedHelperTools/$LABEL" /var/run/mac-siri-remote-voice.sock /var/log/mac-siri-remote-voice-helper.log
sudo rm -rf /var/db/mac-siri-remote-voice
echo "✅ 已卸载。"
