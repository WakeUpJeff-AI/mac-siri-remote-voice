# Architecture

```
┌──────────── root (LaunchDaemon) ────────────┐        ┌──────────── user (menu bar app) ─────────────┐
│ srv-helper                                  │  unix  │ Siri Remote Voice.app                        │
│  • verifies PacketLogger is Apple-signed    │ socket │  Voice: HelperClient → Recorder → Transcriber│
│  • enables BT HCI debug traces while in use │ ─────▶ │  Input: RemoteHID + TouchInput → GestureEngine│
│  • packetlogger convert -o (root-only dir)  │ voice  │  Engine: ModeManager → Bindings → ActionRunner│
│  • PklgVoiceExtractor → voice frames only   │ frames │  UI: StatusMenu, HUD, AppWheel, Settings      │
└─────────────────────────────────────────────┘        └───────────────────────────────────────────────┘
```

## Repository layout
```
Package.swift                SwiftPM: library SRVCore (pure logic) + tests
Sources/SRVCore/             pure, testable, no AppKit/IOKit:
  Voice/                     VoiceFrameParser, PklgVoiceExtractor (upstream), HelperProtocol,
                             FileFollower (sleeps until the capture file grows)
  Model/                     RemoteControl, Trigger, Action, Binding, Mode, Settings, Catalog, Defaults
  Engine/                    GestureEngine (single/double/long/repeat), BindingResolver, CircularScrollDetector
Sources/Helper/              srv-helper daemon (compiled with four SRVCore/Voice files)
Sources/App/                 the menu bar app (compiled with all SRVCore sources)
  Core/ Voice/ Input/ UI/
Tests/SRVCoreTests/          swift test
build.sh  install.sh  uninstall.sh
scripts/                     install-helper.sh, uninstall-helper.sh, make-signing-identity.sh
docs/                        ARCHITECTURE, SECURITY
```
The app and helper are compiled with `swiftc` by `build.sh` (no Xcode project), the same way the
upstream project builds, so private-framework and bridging-header handling stays simple.
`SRVCore` sources are compiled into both binaries and also built/tested by SwiftPM.

## Helper ↔ app protocol (`HelperProtocol.swift`)
- Socket: `/var/run/mac-siri-remote-voice.sock`, mode 0666 but every accepted peer is checked with
  `getpeereid`; only the UID recorded at install time (`--allow-uid`) is served.
- Connection = demand. While ≥1 client is connected the helper captures; 10 s after the last
  client disconnects it stops capture, deletes the capture file and restores BT debug settings.
- Helper → app messages, each `[type u8][length u16 LE][payload]`:
  - `0x00 hello`: payload `{"version":1}` JSON.
  - `0x01 voiceFrame`: `[sequence u16 LE][attributeHandle u16 LE][opus bytes]`.
  - `0x02 status`: JSON `{"state":"capturing|idle|error","detail":"…"}`.
- App → helper: nothing is parsed; any bytes are discarded. Max client count 4.

## App internals
- `RemoteHID`: IOHIDManager, Apple vendor 0x004C + known product IDs; seizes non-0x20 interfaces;
  maps (usagePage, usage) → `RemoteControl` (table from upstream `identifyButton`).
  Seizing does NOT stop macOS from acting on Mute, Play/Pause and Volume ± (the remote's
  `AppleEmbeddedBluetoothButtons` HID service delivers them anyway; measured on an A2854), so these
  are `RemoteControl.isSystemHandled`: BindingResolver never returns an action for them and
  Settings shows them as fixed system keys.
- `RemoteBatteryMonitor`: CoreBluetooth, reads the remote's BLE Battery Service (0x180F) on
  connect, subscribes to level notifications and re-reads every 5 min → `AppState.remoteBattery`;
  `LowBatteryWarning` (SRVCore) toasts once at ≤ 15 %. IORegistry has no BatteryPercent for it.
- Scrolling: every scroll the app posts goes through `SystemScrollDirection.toPosted`, because macOS
  applies the system "natural scrolling" preference to posted scroll events too; the app's own
  `naturalScroll` setting is therefore independent of the system one.
- `TouchInput`: MultitouchSupport private framework (remote = non-built-in device with surface
  < 6000 units); emits swipes, ring spin (CircularScrollDetector, minRadius 0.35), pointer deltas,
  and absolute ring angle (for the app wheel).
- `GestureEngine` (SRVCore, pure, clock injected): per control, given which press kinds are bound,
  emits `.single/.double/.long` or immediate `down/up/repeat` events. Double window 0.30 s, long
  0.50 s, repeat delay 0.40 s / interval 0.07 s.
- `BindingResolver` (SRVCore): (mode, overlay, trigger) → Action, with inheritance from 通用.
- `ActionRunner`: executes `Action` (CGEvent keys, NSWorkspace apps, AX window ops, media keys,
  System Events only for desktop switching, CGEvent mouse/scroll).
- `ModeManager`: frontmost-app observer + manual override + mouse overlay.
- Voice: `HelperClient` (reconnecting socket reader) → `VoiceController` / `VoiceUtterance`
  (Opus decode) → `Transcriber` (ephemeral URLSession) → `TextOutput`.
- UI: AppKit `NSStatusItem` + SwiftUI views hosted in NSPanels/NSWindow.
- Storage: `~/Library/Application Support/io.github.wakeupjeff-ai.siri-remote-voice/settings.json`
  (0600) and `history.json` (0600); the API key is a generic password in the login Keychain.

## Threading
HID, touch-derived events and all actions run on the main run loop. MultitouchSupport callbacks
arrive on a private thread: TouchInput does its maths there and hops to main for output.
Helper socket reading runs on a private serial queue and hops to main per batch.

## What runs when nothing is happening
- Helper, no app connected: nothing. It waits on its socket.
- Helper, capturing: one thread blocked in `kevent` on the capture file. It wakes when
  PacketLogger appends. Traffic that is not the remote's voice is read in batches (at most about
  20 wake-ups a second however busy Bluetooth is); once voice frames appear it reads at once.
  The capture itself (bluetoothd traces → PacketLogger → file) is the real cost and runs for as
  long as the app stays connected.
- App: HID, touch and Bluetooth callbacks only. No timers while the remote is idle except a
  battery re-read every 5 min (30 s tolerance) and, while the remote is connected, a touch-device
  rescan every 3 s (1 s tolerance). Gesture, recording and HUD timers exist only while a button is
  held or a recording is running. If the helper is not installed the app looks for its socket
  with a 2 → 30 s backoff.
- Setting `pauseCaptureWhenRemoteAway` (off by default): the app drops its helper connection 60 s
  after the remote disconnects and reconnects when it is back, so nothing is captured while the
  remote sleeps. The price is a slower first take after it wakes.

## Build
- `./build.sh` compiles both binaries with `swiftc`, links libopus statically (Homebrew's, or
  the official source built into `build/deps`), assembles the bundle and signs it.
  `UNIVERSAL=1` builds arm64 + x86_64. `swift test` runs the SRVCore tests.
- Signing: if a local identity "Siri Remote Voice Local" exists (created by
  `scripts/make-signing-identity.sh`) it is used so macOS permissions survive rebuilds; otherwise
  ad-hoc. The app is built without the hardened runtime (MultitouchSupport callback requirement).

## Decisions
1. Voice frames are extracted inside the root helper so the full Bluetooth capture (which includes
   other devices' traffic, e.g. keyboards) is never readable by the user session.
2. No virtual microphone / CoreAudio HAL plug-in (upstream's caused a coreaudiod storm).
3. No shell or free-form AppleScript actions (keyboard shortcuts cover the use cases).
4. Upstream GPL-3.0 code is reused → this project is GPL-3.0-or-later.
