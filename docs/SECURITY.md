# Security model

Siri Remote Voice has two parts: a menu bar app that runs as you, and a small background service
(`srv-helper`) that runs as root. This page says what each one can touch and what protects it.

## What is worth protecting
- Your OpenAI API key (it costs money if leaked). Stored only in your login Keychain
  (service `io.github.wakeupjeff-ai.siri-remote-voice`, account `openai-api-key`). Never written to
  a file, never logged.
- The Bluetooth capture. While it runs it contains the traffic of every Bluetooth device on this
  Mac, including what is typed on a Bluetooth keyboard.
- Your voice audio and the transcripts.
- The root privileges of the background service.

## Threats and what is done about them
| Threat | What is done |
|---|---|
| Another local user or process reads the full Bluetooth capture | The capture lives in `/var/db/mac-siri-remote-voice/` (root, 0700). Only the remote's voice frames leave the helper. The file is rotated at 64 MB and deleted when capture stops or the helper exits. |
| Another local user connects to the helper socket | Every connection is checked with `getpeereid` against the user ID recorded at install; others are closed at once. The app in turn only trusts a root-owned peer. |
| The helper is tricked into running a different program as root | `/Applications/PacketLogger.app` is writable by the user, so it is never run in place. On each capture start the bundle is copied into `/var/db/mac-siri-remote-voice/bin` (root, 0700), the copy's Apple signature is checked (`anchor apple`, identifiers `com.apple.PacketLogger` / `com.apple.packetlogger`), and only the copy runs. The helper binary and its plist are root-owned in `/Library/PrivilegedHelperTools` and `/Library/LaunchDaemons`. Accepted risk: at install time the helper is copied from the app bundle, which the user can write; malware running as the user could equally replace the whole app. |
| Malformed Bluetooth data crashes or exploits the parser | The parser is bounds-checked and tested with truncated and random input; launchd restarts the helper if it dies. |
| Input from clients | The helper never parses bytes sent by a client. |
| Bluetooth debug settings left switched on | The helper puts `com.apple.MobileBluetooth.debug` back exactly as it was 10 s after the app disconnects, on SIGTERM, and at start-up if a previous run left a marker. |
| The API key leaks through the repository, logs or a crash | Keychain only; never logged; nothing in the repository reads a key from a file. |
| Transcripts or audio kept unexpectedly | The network session has no cache. History is a local file (0600), can be switched off and cleared. Audio is kept in memory only and never written to disk. |
| The transcription endpoint is changed to plain HTTP or another host | Only `https://api.openai.com` is accepted (host pinned, no user info in the URL); redirects elsewhere are refused. |
| Other programs use the app to inject keystrokes | The app only posts events in response to the remote. There is no IPC that lets another process trigger an action, and no shell or free-form AppleScript actions (the only script is a fixed System Events key code for switching desktops). |
| Bluetooth access | CoreBluetooth is used only to read the standard Battery Service (0x180F) of the already connected remote. The app never writes characteristics, scans, pairs or touches other devices. |
| A tampered settings file | Settings are decoded with defaults on error; actions are a closed list (no arbitrary commands). |

## Known remaining risks (accepted)
- Voice frames are recognised by their framing (ATT notification on CID 4, Opus TOC 0xB8), not
  pinned to the remote's connection. Another connected Bluetooth LE device sending identically
  framed notifications could inject audio into a recording.
- While capture runs, a root-only file on disk contains all Bluetooth traffic. By default capture
  runs whenever the app is open and voice is not paused. Pausing voice from the menu bar, quitting
  the app, or the setting "遥控器断开 1 分钟后暂停后台抓包" shortens that window.
- The app is not signed with an Apple Developer ID (ad-hoc or a local self-signed identity).
- The touch surface is read through Apple's private MultitouchSupport framework, and the
  microphone through Apple's PacketLogger debug tool. Both are undocumented behaviour that a macOS
  update can change.

## Permissions
Input Monitoring (read the remote's buttons), Accessibility (send keys and clicks, move windows,
paste text), Automation → System Events (switching desktops only), Bluetooth (read the remote's
battery). The background service needs root and is installed once with an administrator password.
