#!/bin/bash
#
# Build Ghostty.app on a machine with Command Line Tools but without a full
# Xcode installation.
#
# The upstream build (`zig build`) drives `xcodebuild` to compile the Swift
# app and `xcrun metal` to compile the shaders. Neither tool exists in the
# Command Line Tools. This script takes the two artifacts that Zig produces
# (the GhosttyKit static library and the shared resources) and compiles the
# Swift/ObjC app itself with `swiftc` and `clang`.
#
# Prebuilt inputs (nibs, asset catalog, Sparkle) are copied from an installed
# official Ghostty release. The .xib sources in this repository are unchanged
# since that release, so the nibs are byte-for-byte equivalent to what Xcode
# would produce. This is a local development convenience only; the supported
# build remains `zig build` with a full Xcode install.
#
# Usage:
#   macos/scripts/build-without-xcode.sh [--debug] [--clean]
#
# Environment:
#   GHOSTTY_PREBUILT_METALLIB  prebuilt metallib (required if Zig was built
#                              with the same env var)
#   GHOSTTY_REFERENCE_APP      official Ghostty.app to copy resources from
#                              (default: /Applications/Ghostty.app)
#   GHOSTTY_SPARKLE_FRAMEWORK  full Sparkle.framework with ObjC modules
#                              (default: ~/Developer/deps/Sparkle.framework,
#                              falling back to the reference app bundle)
#
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
MACOS="$ROOT/macos"
BUILD="$MACOS/build/Local"
APP="$BUILD/Ghostty.app"
CONFIG="ReleaseLocal"
REFERENCE_APP="${GHOSTTY_REFERENCE_APP:-/Applications/Ghostty.app}"
SPARKLE_FRAMEWORK="${GHOSTTY_SPARKLE_FRAMEWORK:-$HOME/Developer/deps/Sparkle.framework}"
if [[ ! -f "$SPARKLE_FRAMEWORK/Modules/module.modulemap" ]]; then
    SPARKLE_FRAMEWORK="$REFERENCE_APP/Contents/Frameworks/Sparkle.framework"
fi
SDK="$(xcrun --show-sdk-path)"
DEPLOYMENT_TARGET="13.0"
ARCH="$(uname -m)"

while [[ $# -gt 0 ]]; do
    case "$1" in
        --debug) CONFIG="Debug"; shift ;;
        --clean) rm -rf "$BUILD"; shift ;;
        *) echo "unknown argument: $1" >&2; exit 1 ;;
    esac
done

if [[ ! -d "$REFERENCE_APP" ]]; then
    echo "error: reference Ghostty.app not found at $REFERENCE_APP" >&2
    echo "hint: set GHOSTTY_REFERENCE_APP to an official Ghostty.app" >&2
    exit 1
fi

XCFFRAMEWORK="$MACOS/GhosttyKit.xcframework"
HEADERS="$XCFFRAMEWORK/macos-$ARCH/Headers"
STATICLIB="$XCFFRAMEWORK/macos-$ARCH/libghostty.a"
# Upstream renamed the static library; accept either name.
if [[ ! -f "$STATICLIB" && -f "$XCFFRAMEWORK/macos-$ARCH/libghostty-internal.a" ]]; then
    STATICLIB="$XCFFRAMEWORK/macos-$ARCH/libghostty-internal.a"
fi

if [[ ! -f "$STATICLIB" ]]; then
    echo "error: missing $STATICLIB" >&2
    echo "hint: run the Zig build first (see macos/scripts/README.md)" >&2
    exit 1
fi

echo "==> preparing $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"

echo "==> compiling Objective-C helpers"
OBJ_DIR="$BUILD/obj"
mkdir -p "$OBJ_DIR"
OBJ_FILES=()
for src in "$MACOS/Sources/Helpers/ObjCExceptionCatcher.m" \
           "$MACOS/Sources/Helpers/VibrantLayer.m"; do
    obj="$OBJ_DIR/$(basename "${src%.m}").o"
    clang -fobjc-arc -O2 -mmacosx-version-min="$DEPLOYMENT_TARGET" \
        -isysroot "$SDK" -c "$src" -o "$obj"
    OBJ_FILES+=("$obj")
done

echo "==> collecting Swift sources"
SWIFT_FILES=()
while IFS= read -r -d '' f; do
    # The Xcode project excludes this file from the app target.
    case "$f" in
        */Features/Custom\ App\ Icon/DockTilePlugin.swift) continue ;;
    esac
    SWIFT_FILES+=("$f")
done < <(find "$MACOS/Sources" -name '*.swift' -print0 | sort -z)

echo "==> compiling ${#SWIFT_FILES[@]} Swift files (${CONFIG})"
SWIFT_FLAGS=(
    -sdk "$SDK"
    -module-name Ghostty
    -target "${ARCH}-apple-macos${DEPLOYMENT_TARGET}"
    -swift-version 5
    -enable-bare-slash-regex
    -I "$HEADERS"
    -Xcc -I -Xcc "$MACOS/Sources/Helpers"
    -import-objc-header "$MACOS/Sources/App/ghostty-bridging-header.h"
    -F "$(dirname "$SPARKLE_FRAMEWORK")"
    -framework Sparkle
    -Xlinker -rpath -Xlinker "@executable_path/../Frameworks"
    -Xlinker -rpath -Xlinker "@loader_path/../Frameworks"
    -framework Metal -framework MetalKit -framework QuartzCore
    -framework CoreText -framework CoreGraphics -framework Carbon
    -framework IOKit -framework Security -framework UniformTypeIdentifiers
    -framework CoreServices -framework Foundation
    -lc++
    -o "$APP/Contents/MacOS/ghostty"
)
if [[ "$CONFIG" == "Debug" ]]; then
    SWIFT_FLAGS+=(-Onone -g -DDEBUG)
else
    SWIFT_FLAGS+=(-O)
fi

swiftc "${SWIFT_FLAGS[@]}" "${SWIFT_FILES[@]}" "${OBJ_FILES[@]}" "$STATICLIB"

echo "==> copying prebuilt UI resources (nibs, assets)"
for item in MainMenu.nib About.nib ClipboardConfirmation.nib \
            ConfigurationErrors.nib QuickTerminal.nib Terminal.nib \
            TerminalHiddenTitlebar.nib TerminalTabsTitlebarTahoe.nib \
            TerminalTabsTitlebarVentura.nib TerminalTransparentTitlebar.nib \
            Assets.car Ghostty.icns Ghostty.sdef; do
    cp -R "$REFERENCE_APP/Contents/Resources/$item" "$APP/Contents/Resources/"
done

echo "==> copying Ghostty shared resources"
if [[ -d "$ROOT/zig-out/share" ]]; then
    cp -R "$ROOT/zig-out/share/." "$APP/Contents/Resources/"
else
    echo "warning: no zig-out/share; terminal resources will be missing" >&2
fi

echo "==> copying Sparkle"
cp -R "$SPARKLE_FRAMEWORK" "$APP/Contents/Frameworks/"

echo "==> generating Info.plist"
python3 - "$REFERENCE_APP/Contents/Info.plist" "$APP/Contents/Info.plist" \
    "$ROOT" <<'PY'
import plistlib, subprocess, sys

reference, dest, root = sys.argv[1:4]
with open(reference, "rb") as f:
    info = plistlib.load(f)

commit = subprocess.check_output(
    ["git", "-C", root, "rev-parse", "--short=9", "HEAD"], text=True
).strip()

info["CFBundleShortVersionString"] = "1.4.1-touchbar"
info["CFBundleVersion"] = "1"
info["GhosttyCommit"] = commit
info["GhosttyBuild"] = "touchbar-local"

# The dock tile plugin is a separate target that this script does not build.
info.pop("NSDockTilePlugIn", None)

with open(dest, "wb") as f:
    plistlib.dump(info, f)
PY

printf 'APPL????' > "$APP/Contents/PkgInfo"

echo "==> signing (ad-hoc)"
codesign --force --deep --sign - \
    --entitlements "$MACOS/GhosttyDebug.entitlements" \
    "$APP" >/dev/null

echo "==> done: $APP"
