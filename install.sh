#!/bin/zsh
# Builds Siri Remote Voice on this Mac, installs it and starts it.
#
#   ./install.sh                      install to ~/Applications
#   INSTALL_DIR=/Applications ./install.sh
#   NO_LAUNCH=1 ./install.sh          install without starting it
#
# Build options (UNIVERSAL=1, OPUS_PREFIX=…, SIGN_IDENTITY=…) are passed on to build.sh.
# This script never asks for a password. The background service that reads the remote's
# microphone is installed later from the app (设置 › 状态 › 后台服务 › 安装), with a normal
# macOS administrator prompt.
set -euo pipefail
cd "${0:A:h}"

APP_NAME="Siri Remote Voice"
BUNDLE_ID="io.github.wakeupjeff-ai.siri-remote-voice"
INSTALL_DIR="${INSTALL_DIR:-$HOME/Applications}"
TARGET="$INSTALL_DIR/$APP_NAME.app"

# Never replace a different app that happens to have the same name.
if [[ -d "$TARGET" ]]; then
  existing="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$TARGET/Contents/Info.plist" 2>/dev/null || true)"
  if [[ "$existing" != "$BUNDLE_ID" ]]; then
    echo "There is already a different \"$APP_NAME.app\" in $INSTALL_DIR (bundle id: ${existing:-unknown})." >&2
    echo "Not replacing it. Move it away, or choose another folder: INSTALL_DIR=/some/folder ./install.sh" >&2
    exit 1
  fi
fi

./build.sh

if [[ -d "$TARGET" ]]; then
  # Quit the installed copy (only this one) before replacing it. SIGTERM lets it release the remote.
  if pkill -TERM -f "^$TARGET/Contents/MacOS/SiriRemoteVoice" 2>/dev/null; then
    for _ in {1..10}; do
      pgrep -f "^$TARGET/Contents/MacOS/SiriRemoteVoice" >/dev/null 2>&1 || break
      sleep 0.5
    done
  fi
fi

mkdir -p "$INSTALL_DIR"
rm -rf "$TARGET"
ditto "build/$APP_NAME.app" "$TARGET"
echo "Installed: $TARGET"

if [[ "${NO_LAUNCH:-0}" != "1" ]]; then
  open "$TARGET"
  cat <<'NEXT'

Started. The Settings window opens on the 状态 (Status) tab. Go down the list until every row is green:
  1. 遥控器      pair the Siri Remote: hold Back (<) and Volume + for about 5 seconds,
                 then click 连接 in System Settings > Bluetooth
  2. 后台服务    click 安装 and enter your Mac password (once)
  3. PacketLogger  download "Additional Tools for Xcode" from developer.apple.com/download/all
                 (free Apple ID) and drag Hardware/PacketLogger.app into /Applications
  4. 辅助功能 / 输入监控  click 去允许 and switch Siri Remote Voice on
  5. OpenAI API Key  paste your own key on the 通用 tab
Then hold the Siri button on the remote, speak, and release.
NEXT
fi
