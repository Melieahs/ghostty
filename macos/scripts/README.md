# Building Ghostty.app without Xcode

> **This is no longer the primary build path.** The app is built by
> `.github/workflows/build-macos.yml` on a `macos-15-intel` runner; see
> `TOUCHBAR.md` → Building. The script below remains useful for quick local
> verification on a machine without a full Xcode install.

This directory contains a local-only build path used to verify the Touch Bar
work on a machine that has Command Line Tools but not a full Xcode install.
The supported build remains upstream's `zig build` with Xcode.

## Why this exists

Upstream's macOS build uses three Xcode tools that Command Line Tools does not
ship:

| Tool | Used for | Local substitute |
| --- | --- | --- |
| `xcodebuild -create-xcframework` | wrapping `libghostty.a` into `GhosttyKit.xcframework` | `~/Developer/tools/xcodebuild` shim (not in this repo) |
| `xcrun metal` / `metallib` | compiling the renderer shaders | prebuilt `Ghostty.metallib` + `GHOSTTY_PREBUILT_METALLIB` |
| `ibtool` / `actool` | compiling xibs and `Assets.xcassets` | nibs/assets copied from an installed release |

The shader escape hatch is the only change to upstream build code:

```zig
// src/build/MetallibStep.zig
if (b.graph.environ_map.get("GHOSTTY_PREBUILT_METALLIB")) |prebuilt| { ... }
```

It is opt-in and has no effect on normal builds.

## Prerequisites

- Zig 0.17.0 (`brew install zig` or a tarball from ziglang.org)
- Command Line Tools with the macOS SDK (`xcode-select -p`)
- An official Ghostty.app installed for nibs, assets and Sparkle 2.9.6.
  The `.xib` sources in this repo are unchanged since Ghostty 1.4.0, so the
  installed nibs are equivalent to what Xcode would produce.
- `GHOSTTY_PREBUILT_METALLIB`: a `.metallib` built from a matching shader
  version. The local verification used the metallib embedded in the official
  Ghostty 1.4.0 binary.

## Build

```bash
cd ghostty-touchbar

# 1. Build libghostty + resources + xcframework.
#    PATH must include the xcodebuild shim and Zig.
export PATH="$HOME/Developer/tools:$HOME/.local/bin:$PATH"
export GHOSTTY_PREBUILT_METALLIB=/tmp/Ghostty-1.4.0.metallib
zig build -Doptimize=Debug \
    -Dxcframework-target=native \
    -Demit-xcframework=true \
    -Demit-macos-app=false \
    -Demit-docs=false -Demit-themes=false -Di18n=false

# 2. Compile and package the app.
macos/scripts/build-without-xcode.sh
```

Result: `macos/build/Local/Ghostty.app` (ad-hoc signed).

## Notes

- Use `-Doptimize=ReleaseFast` for a usable build. Debug builds of
  libghostty show the in-app "You're running a debug build" warning and are
  intentionally much slower.
- `-Dxcframework-target=native` is required on this machine: the default
  universal build also compiles an arm64 slice, which is slow and useless on
  an Intel host.
- `-Di18n=false` avoids `msgfmt`, which is not part of Command Line Tools.
- The script compiles with `-module-name Ghostty`; the MainMenu nib refers to
  Swift classes by their mangled name (`_TtC7Ghostty11AppDelegate`), so a
  different module name silently breaks the app delegate.
- Sparkle is copied from the official release tarball
  (`Sparkle-2.9.6.tar.xz`) because the framework inside the shipped app has
  its `Modules` directory stripped.
- For side-by-side testing with an installed Ghostty, copy the app and change
  `CFBundleIdentifier` before signing, e.g.
  `com.mitchellh.ghostty.touchbar`. Keep the official identifier for a real
  build so config and saved state stay compatible.

## Do not use for distribution

This path is for development verification only. It is ad-hoc signed, uses a
prebuilt shader library, and reuses resources from an installed app. Release
builds must go through upstream's Xcode-based process.
