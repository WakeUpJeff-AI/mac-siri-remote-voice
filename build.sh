#!/bin/zsh
# Builds "Siri Remote Voice.app" (menu bar app + its capture helper) into ./build.
#
#   ./build.sh               build for this Mac
#   UNIVERSAL=1 ./build.sh   build for both Apple Silicon and Intel Macs
#   ZIP=1 ./build.sh         also make dist/Siri-Remote-Voice.zip (for a GitHub Release)
#
# Needs Apple's command line tools (run `xcode-select --install` once). Full Xcode is normally
# not needed: if the newest SDK cannot compile the settings window without Xcode, an older SDK
# from the command line tools is used, and if there is none the script says what to do.
#
# The one library the app needs is Opus, the audio codec the remote's microphone uses:
#   - if Homebrew's opus is installed (`brew install opus`), it is used;
#   - otherwise the official Opus source (about 8 MB) is downloaded from xiph.org, checked
#     against a fixed SHA-256, and compiled into build/deps. Nothing is installed on your Mac.
#   Other choices:  OPUS_PREFIX=/path/with/include+lib ./build.sh   use your own static libopus
#                   OPUS_FROM_SOURCE=1 ./build.sh                  ignore Homebrew
#
# Signing: there is no Apple Developer ID. The app is signed "ad hoc", or with the local identity
# "Siri Remote Voice Local" if you created one (scripts/make-signing-identity.sh), which keeps
# macOS permissions across rebuilds. SIGN_IDENTITY=- forces ad hoc.
set -euo pipefail
cd "${0:A:h}"

VERSION="1.0.0"
BUILD_NUMBER="1"
APP_NAME="Siri Remote Voice"
EXECUTABLE="SiriRemoteVoice"
MIN_MACOS="14.0"
APP="build/$APP_NAME.app"

OPUS_VERSION="1.6.1"
OPUS_SHA256="6ffcb593207be92584df15b32466ed64bbec99109f007c82205f0194572411a1"
OPUS_URLS=(
  "https://downloads.xiph.org/releases/opus/opus-$OPUS_VERSION.tar.gz"
  "https://ftp.osuosl.org/pub/xiph/releases/opus/opus-$OPUS_VERSION.tar.gz"
)

if ! command -v swiftc >/dev/null; then
  echo "swiftc not found. Run this once, then try again:  xcode-select --install" >&2
  exit 1
fi

mkdir -p build/module-cache

# From the macOS 27 SDK on, SwiftUI's @State needs a compiler plug-in that ships with full Xcode
# but not with the command line tools. If the default SDK can't compile a SwiftUI view here, use
# an older SDK that the command line tools also install (it builds the same app).
swiftui_compiles() {
  print -r -- 'import SwiftUI
struct Probe: View { @State private var on = false; var body: some View { Toggle("x", isOn: $on) } }' > build/probe.swift
  swiftc -typecheck -parse-as-library -swift-version 5 -target "$(uname -m)-apple-macosx$MIN_MACOS" \
    -module-cache-path build/module-cache build/probe.swift >/dev/null 2>&1
}
if ! swiftui_compiles; then
  found=""
  for sdk in "$(xcode-select -p)"/SDKs/MacOSX*.sdk(NOn); do
    if SDKROOT="${sdk:A}" swiftui_compiles; then found="${sdk:A}"; break; fi
  done
  rm -f build/probe.swift
  if [[ -z "$found" ]]; then
    cat >&2 <<'MSG'
This Mac's command line tools cannot compile the settings window (SwiftUI needs a compiler
plug-in that only full Xcode has on this macOS version). Two ways out:
  1. Install Xcode from the App Store (free), open it once, then run:
       sudo xcode-select -s /Applications/Xcode.app
     and run this script again.
  2. Or download the ready-made app from the Releases page (see README, 办法三).
MSG
    exit 1
  fi
  export SDKROOT="$found"
  echo "Using SDK $SDKROOT (the default SDK needs full Xcode for SwiftUI)"
fi
rm -f build/probe.swift

if [[ "${UNIVERSAL:-0}" == "1" ]]; then
  ARCHS=(arm64 x86_64)
else
  ARCHS=("$(uname -m)")
fi

# ---------------------------------------------------------------- Opus (static library)

# Prints the prefix (a folder with include/opus/opus.h and lib/libopus.a) for one architecture.
opus_prefix_for() {
  local arch="$1"
  if [[ -n "${OPUS_PREFIX:-}" ]]; then
    echo "$OPUS_PREFIX"; return
  fi
  if [[ "${OPUS_FROM_SOURCE:-0}" != "1" ]] && command -v brew >/dev/null; then
    local brewed
    brewed="$(brew --prefix opus 2>/dev/null || true)"
    if [[ -n "$brewed" && -f "$brewed/lib/libopus.a" && -f "$brewed/include/opus/opus.h" ]] \
       && lipo -archs "$brewed/lib/libopus.a" 2>/dev/null | grep -qw "$arch"; then
      echo "$brewed"; return
    fi
  fi
  build_opus_from_source "$arch" >&2
  echo "$PWD/build/deps/opus-$arch"
}

build_opus_from_source() {
  local arch="$1"
  local prefix="$PWD/build/deps/opus-$arch"
  [[ -f "$prefix/lib/libopus.a" ]] && return 0
  local tarball="build/deps/opus-$OPUS_VERSION.tar.gz"
  mkdir -p build/deps
  if [[ ! -f "$tarball" ]] || ! echo "$OPUS_SHA256  $tarball" | shasum -a 256 -c - >/dev/null 2>&1; then
    rm -f "$tarball"
    local url
    for url in "${OPUS_URLS[@]}"; do
      echo "Downloading Opus $OPUS_VERSION source: $url"
      curl -fsSL --retry 2 -o "$tarball" "$url" && break
      rm -f "$tarball"
    done
    [[ -f "$tarball" ]] || { echo "Could not download Opus. Check the network, or run: brew install opus" >&2; exit 1; }
  fi
  if ! echo "$OPUS_SHA256  $tarball" | shasum -a 256 -c - >/dev/null; then
    echo "The downloaded Opus source does not match the expected SHA-256. Stopping." >&2
    rm -f "$tarball"
    exit 1
  fi
  echo "Compiling Opus $OPUS_VERSION for $arch (about a minute)…"
  # Built in a temporary folder: Opus's own build scripts break when the path has a space in it.
  local work
  work="$(mktemp -d "${TMPDIR:-/tmp}/opus-build.XXXXXX")"
  if [[ "$work" == *" "* ]]; then
    echo "The temporary folder ($work) has a space in its path, which Opus's build cannot handle." >&2
    echo "Run again with a TMPDIR without spaces, or: brew install opus" >&2
    exit 1
  fi
  tar -xzf "$tarball" -C "$work" --strip-components 1
  (
    cd "$work"
    local host=()
    [[ "$arch" == "$(uname -m)" ]] || host=(--host="$([[ $arch == arm64 ]] && echo aarch64 || echo x86_64)-apple-darwin")
    ./configure $host --disable-shared --enable-static --disable-doc --disable-extra-programs \
      CC="xcrun clang" CFLAGS="-O2 -arch $arch -mmacosx-version-min=$MIN_MACOS" >configure.log 2>&1 \
      || { tail -20 configure.log >&2; exit 1; }
    make -j"$(sysctl -n hw.ncpu)" >make.log 2>&1 || { tail -20 make.log >&2; exit 1; }
  ) || { rm -rf "$work"; exit 1; }
  rm -rf "$prefix"
  mkdir -p "$prefix/lib" "$prefix/include/opus"
  cp "$work/.libs/libopus.a" "$prefix/lib/"
  cp "$work"/include/opus*.h "$prefix/include/opus/"
  rm -rf "$work"
}

# ---------------------------------------------------------------- compile

rm -rf "$APP" build/bin
mkdir -p build/bin

HELPER_SOURCES=(
  Sources/SRVCore/Voice/VoiceFrameParser.swift
  Sources/SRVCore/Voice/PklgTailReader.swift
  Sources/SRVCore/Voice/HelperProtocol.swift
  Sources/SRVCore/Voice/FileChangeWaiter.swift
  Sources/Helper/main.swift
)
APP_SOURCES=(${(f)"$(find Sources/SRVCore Sources/App -name '*.swift' | sort)"})

for arch in $ARCHS; do
  target="$arch-apple-macosx$MIN_MACOS"
  opus="$(opus_prefix_for "$arch")"
  [[ -f "$opus/lib/libopus.a" && -f "$opus/include/opus/opus.h" ]] \
    || { echo "No usable libopus in $opus" >&2; exit 1; }
  echo "Compiling for $arch (Opus: $opus)"

  swiftc -O -swift-version 5 -target "$target" \
    -module-cache-path build/module-cache \
    -framework Security \
    $HELPER_SOURCES \
    -o "build/bin/srv-helper-$arch"

  swiftc -O -swift-version 5 -target "$target" \
    -module-name SiriRemoteVoice \
    -module-cache-path build/module-cache \
    -import-objc-header Sources/App/Bridging.h \
    -I"$opus/include" "$opus/lib/libopus.a" \
    -F /System/Library/PrivateFrameworks -framework MultitouchSupport \
    -framework AppKit -framework SwiftUI -framework IOKit -framework Carbon \
    -framework ApplicationServices -framework AVFoundation -framework Security \
    -framework ServiceManagement -framework Combine -framework CoreBluetooth \
    $APP_SOURCES \
    -o "build/bin/$EXECUTABLE-$arch" \
    2> >(grep -v "was built for newer 'macOS' version" >&2)   # noise from Homebrew's libopus
done

# ---------------------------------------------------------------- bundle

mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
if (( ${#ARCHS} > 1 )); then
  lipo -create build/bin/$EXECUTABLE-* -output "$APP/Contents/MacOS/$EXECUTABLE"
  lipo -create build/bin/srv-helper-* -output build/srv-helper
else
  cp "build/bin/$EXECUTABLE-$ARCHS[1]" "$APP/Contents/MacOS/$EXECUTABLE"
  cp "build/bin/srv-helper-$ARCHS[1]" build/srv-helper
fi
rm -rf build/bin
cp build/srv-helper "$APP/Contents/Resources/srv-helper"
cp scripts/install-helper.sh scripts/uninstall-helper.sh "$APP/Contents/Resources/"
# The licences travel with the binary (GPL-3.0 for the app, BSD for the statically linked Opus).
cp LICENSE NOTICE Opus-LICENSE.txt "$APP/Contents/Resources/"
sed -e "s/__VERSION__/$VERSION/" -e "s/__BUILD__/$BUILD_NUMBER/" Resources/Info.plist > "$APP/Contents/Info.plist"

# ---------------------------------------------------------------- sign

LOCAL_IDENTITY="Siri Remote Voice Local"
if [[ -z "${SIGN_IDENTITY:-}" ]]; then
  if security find-identity -p codesigning 2>/dev/null | grep -q "$LOCAL_IDENTITY"; then
    SIGN_IDENTITY="$LOCAL_IDENTITY"
  else
    SIGN_IDENTITY="-"
  fi
fi
# No hardened runtime: the private touch-surface framework's callbacks need it off.
codesign --force --sign "$SIGN_IDENTITY" "$APP/Contents/Resources/srv-helper"
codesign --force --sign "$SIGN_IDENTITY" "$APP"
codesign --verify --deep --strict "$APP"

if [[ "${ZIP:-0}" == "1" ]]; then
  mkdir -p dist
  rm -f dist/Siri-Remote-Voice.zip
  ditto -c -k --keepParent "$APP" dist/Siri-Remote-Voice.zip
  echo "Packed: dist/Siri-Remote-Voice.zip"
fi

echo "Built: $APP ($VERSION, ${(j:+:)ARCHS}, signed: ${SIGN_IDENTITY/#-/ad hoc})"
