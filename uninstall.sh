#!/bin/zsh
# Removes Siri Remote Voice: the app, its background service, its settings, its history and
# the API key it stored in your Keychain.
#
#   ./uninstall.sh
#   INSTALL_DIR=/some/folder ./uninstall.sh   if you installed it somewhere else
#   KEEP_SETTINGS=1 ./uninstall.sh            keep settings, history and the Keychain item
#
# If the background service is installed, removing it needs your Mac password (sudo).
# If you turned on 开机自动启动, turn it off in the app first
# (or remove it in System Settings > General > Login Items).
set -uo pipefail

APP_NAME="Siri Remote Voice"
BUNDLE_ID="io.github.wakeupjeff-ai.siri-remote-voice"
HELPER_LABEL="$BUNDLE_ID.helper"
HELPER_BIN="/Library/PrivilegedHelperTools/$HELPER_LABEL"
HELPER_PLIST="/Library/LaunchDaemons/$HELPER_LABEL.plist"

# 1. The app. Only a copy with this project's bundle id is touched.
for dir in "${INSTALL_DIR:-$HOME/Applications}" "$HOME/Applications" "/Applications"; do
  app="$dir/$APP_NAME.app"
  [[ -d "$app" ]] || continue
  id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist" 2>/dev/null)"
  if [[ "$id" != "$BUNDLE_ID" ]]; then
    echo "Skipped: $app (a different app with the same name: ${id:-unknown})"
    continue
  fi
  pkill -TERM -f "^$app/Contents/MacOS/SiriRemoteVoice" 2>/dev/null && sleep 1
  rm -rf "$app" && echo "Removed: $app"
done

# 2. The background service (root). Stopping it also restores the Bluetooth debug settings.
if [[ -e "$HELPER_BIN" || -e "$HELPER_PLIST" ]]; then
  echo "Removing the background service (asks for your Mac password):"
  sudo launchctl bootout system "$HELPER_PLIST" 2>/dev/null
  sudo rm -f "$HELPER_PLIST" "$HELPER_BIN" /var/run/mac-siri-remote-voice.sock /var/log/mac-siri-remote-voice-helper.log
  sudo rm -rf /var/db/mac-siri-remote-voice
  echo "Removed the background service"
fi

# 3. Settings, history, Keychain item.
if [[ "${KEEP_SETTINGS:-0}" != "1" ]]; then
  data="$HOME/Library/Application Support/$BUNDLE_ID"
  [[ -d "$data" ]] && rm -rf "$data" && echo "Removed settings and history"
  defaults delete "$BUNDLE_ID" 2>/dev/null
  security delete-generic-password -s "$BUNDLE_ID" -a openai-api-key >/dev/null 2>&1 \
    && echo "Removed the API key from the Keychain"
fi

echo "Done. You can also remove Siri Remote Voice from System Settings > Privacy & Security"
echo "(Accessibility, Input Monitoring, Bluetooth, Automation), and delete PacketLogger.app if"
echo "you installed it only for this."
