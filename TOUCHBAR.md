# Native Touch Bar support for Ghostty on macOS

This fork adds a native `NSTouchBar` to every Ghostty terminal window:

- **New Window** — SF Symbol `macwindow.badge.plus`, runs Ghostty's existing
  `new_window` action.
- **New Tab** — SF Symbol `plus`, runs Ghostty's existing `new_tab` action.
- **Tab list** — an `NSScrubber` listing every tab in the window's native
  `NSWindowTabGroup`, with the real tab title and the system selection
  outline. Tapping a tab selects it. The list scrolls horizontally when it
  does not fit.

Everything is built from stock AppKit controls (`NSTouchBar`,
`NSCustomTouchBarItem`, `NSScrubber`, `NSButton`, `NSScrubberTextItemView`).
There is no SwiftUI drawing, no custom artwork, and no simulated Touch Bar.
The Zig core and libghostty are untouched.

## Why this design

macOS already has a native, window-scoped way to show tabs on the Touch Bar:
`NSScrubber` inside `NSTouchBar`. Using it gives us, for free:

- the system Touch Bar background, blur, and highlight feedback;
- the system selection decoration (`outlineOverlay`);
- free-mode finger scrolling with fade indicators at the edges;
- correct behavior on Macs without a Touch Bar (AppKit simply never asks for
  the bar).

The tab list is read from `NSWindow.tabbedWindows`, which is AppKit's own
native tab group. Ghostty already uses native window tabs for its macOS tabs,
so no parallel tab model is introduced.

## Files

New module (`macos/Sources/Features/TouchBar/`):

| File | Purpose |
| --- | --- |
| `TouchBarController.swift` | Owns one `NSTouchBar` per `TerminalController`, builds the two buttons, and keeps the strip in sync. |
| `TouchBarTabStripView.swift` | Hosts the `NSScrubber`, implements the data source/delegate, and updates items in place. |
| `TouchBarTabItemView.swift` | `NSScrubberTextItemView` subclass: title, truncation, dynamic width, semibold when selected. |
| `ShortcutCommands/ShortcutCommand.swift` | `ShortcutCommand` value type and the persisted `ShortcutCommandStore`. |
| `ShortcutCommands/ShortcutCommandsPopoverBar.swift` | The expanded popover bar: native close button, single-row scrolling command list, execution. |
| `ShortcutCommands/ShortcutCommandsSettingsView.swift` | Management UI (list + editor, drag reorder). |
| `ShortcutCommands/ShortcutCommandsWindowController.swift` | The "Touch Bar Commands" window. |

Integration points (small, deliberate):

| File | Change |
| --- | --- |
| `Features/Terminal/TerminalController.swift` | Creates the controller, attaches the bar in `windowDidLoad`, and refreshes on tab creation/closing/switching/reordering/key changes. |
| `Features/Terminal/BaseTerminalController.swift` | Refreshes the group's bars when a window/tab title changes (covers renames). |
| `App/AppDelegate.swift` | Adds "Touch Bar Commands…" to the application menu. |

No changes are made under `src/` for the feature itself. The one `src/` change
in this branch (`src/build/MetallibStep.zig`) is an opt-in local build
workaround for machines without Xcode; it is inert unless
`GHOSTTY_PREBUILT_METALLIB` is set. See `macos/scripts/README.md`.

## Lifecycle and refresh model

- One `TouchBarController` per `TerminalController`, created lazily and
  attached to the window in `windowDidLoad`. Separate windows therefore show
  separate tab lists.
- `refresh()` never replaces the `NSTouchBar` or its items. It only updates the
  scrubber's items:
  - same windows, different titles → item titles are updated in place;
  - same windows, different selection → `selectedIndex` is updated and the
    selected item is scrolled into view;
  - windows added/removed/reordered → `reloadData()` once.
- Refresh triggers: `relabelTabs()` (new tab, close, mouse reorder, key
  change), `windowDidBecomeKey`, `windowDidBecomeMain`, `windowWillClose`
  (next run loop), `move_tab` (next run loop), and title changes in
  `BaseTerminalController.applyTitleToWindow()`.
- The selected tab is read from `NSWindowTabGroup.selectedWindow`, so the
  strip stays correct even while the app is inactive. The tab group is only
  consulted when a window actually has more than one tab.

## Behaviour

- **New Window / New Tab** call the same `ghostty_surface_binding_action`
  strings (`new_window`, `new_tab`) used by the menu bar and keybindings, so
  Ghostty's window creation, tab placement, config inheritance and undo
  behavior are preserved exactly.
- **Tab switching** calls `makeKeyAndOrderFront` on the selected tab window,
  the same path as clicking a native tab.
- **Title** is `window.title`, i.e. the title Ghostty already computes for the
  native tab bar, including bell markers and user title overrides.
- **Overflow**: the scrubber is in free-scroll mode and shows AppKit's
  additional-content indicators. With few tabs the strip stays at its fixed
  width (500 pt) so adding/removing a tab never reflows the rest of the bar.
- **Macs without a Touch Bar**: nothing is displayed and no behavior changes.

## Shortcut command popover

The rightmost item on the main Touch Bar is an `NSPopoverTouchBarItem`
(SF Symbol `bolt.fill`). Tapping it expands the native Touch Bar popover to the
left, with AppKit drawing the leading X close button (`showsCloseButton =
true`). No close control is added on the trailing side.

The popover content is one `NSScrubber` in a fixed 580x30 strip:

- one compact item per configured command: SF Symbol + short title, centered;
- one trailing "Add" item that opens the management window;
- free horizontal scrolling with AppKit's additional-content indicators when
  the commands do not fit. There is no grid, no wrap, no title bar, and no
  second row.

### Storage

Commands are stored in their own JSON file, never in Ghostty's config:

```
~/Library/Application Support/<bundle id>/touchbar-commands.json
```

Each entry has `id`, `title`, `icon` (SF Symbol name), `command`,
`workingDirectory` (optional) and `requiresConfirmation`. The store writes
atomically, debounces rapid edits, and flushes on app termination.

### Execution

A command runs in the focused surface of the window that owns the popover; it
never creates a shell, window or tab, and never targets another window:

- the command text is sent with `ghostty_surface_text` (paste semantics, so
  bracketed paste is handled by the shell), followed by a synthesized Enter
  key event through `ghostty_surface_key`;
- no synthetic keyboard events are posted through the OS event system;
- the shell process, environment, history and current directory are preserved;
- a configured working directory is applied inside a subshell
  (`( cd -- 'dir' && command )`), so the interactive shell's own directory is
  unchanged; the path is single-quoted with embedded quotes escaped;
- interactive commands such as `htop` work because they run as the foreground
  process of the existing shell;
- `requiresConfirmation` shows a native `NSAlert` sheet with the exact command
  before anything is sent;
- the popover is dismissed before running (or before showing the alert).

### Management UI

"Touch Bar Commands…" in the application menu (and the "Add" item in the
popover) opens a native SwiftUI window: a sidebar list with drag-to-reorder,
and an editor with name, SF Symbol (with preview and a picker of common
symbols), shell command, optional working directory (folder chooser), and a
confirmation toggle. Edits are persisted immediately.

## Building

### GitHub Actions (recommended)

The app is built by [`.github/workflows/build-macos.yml`](.github/workflows/build-macos.yml)
on a `macos-15-intel` runner with Xcode 26 and Zig 0.17.0. Start it from the
Actions tab (`workflow_dispatch`), or push a tag matching `v*-touchbar`:

```bash
git tag v1.4.1-touchbar
git push fork v1.4.1-touchbar
```

The artifact (and, for tags, the release asset) is
`Ghostty-1.4.1-touchbar-macos-x86_64.zip`. The app inside is `Ghostty.app`
with display name `Ghostty` and bundle identifier
`com.mitchellh.ghostty.touchbar`, so it can be installed alongside upstream
Ghostty. The fork version is the upstream version plus a `-touchbar` suffix;
the workflow sets it in the `VERSION` environment variable at the top of the
file.

To install a downloaded artifact:

```bash
ditto -xk Ghostty-1.4.1-touchbar-macos-x86_64.zip /tmp
rm -rf ~/Applications/Ghostty.app
mv /tmp/Ghostty.app ~/Applications/
xattr -dr com.apple.quarantine ~/Applications/Ghostty.app
open ~/Applications/Ghostty.app
```

The build is ad-hoc signed, not notarized; the `xattr` line above clears the
download quarantine flag.

### Local build (full Xcode)

```bash
zig build -Doptimize=ReleaseLocal
```

This produces `macos/build/ReleaseLocal/Ghostty.app` and uses Xcode for the
Swift app, as upstream does.

### Building on a machine with only Command Line Tools

This fork was developed and verified on an Intel Mac with Command Line Tools
only. `macos/scripts/build-without-xcode.sh` builds `libghostty` with Zig and
compiles the Swift app with `swiftc`, reusing the nibs/assets from an
installed official Ghostty. Requirements and caveats are documented in
`macos/scripts/README.md`.

### Testing Touch Bar behavior

Before testing, make sure macOS is showing app controls on the Touch Bar:
System Settings → Keyboard → Touch Bar Settings → "Touch Bar shows" must be
"App Controls" (not "Expanded Control Strip" or "F Keys"). App controls only
appear while Ghostty is the frontmost application; click a Ghostty window
first. The shortcut popover entry is the lightning-bolt button at the far
right of the Ghostty Touch Bar.

1. Launch the app and focus a terminal window.
2. The Touch Bar shows: New Window, New Tab, a separator, then the tab strip.
3. Create a tab with the Touch Bar button and with `Cmd+T`; both appear in the
   strip immediately.
4. Rename a tab (`prompt_tab_title`, the inline tab title editor, or
   AppleScript's `name override`) and confirm the strip label changes.
5. Close a tab and confirm it disappears; switch tabs and confirm the
   selection moves.
6. Open a second window and confirm each window has its own tab list.
7. Drag a tab out to a new window, or use `move_tab`, and confirm the strips
   follow the native order.

Ghostty's AppleScript dictionary is convenient for scripted checks:

```applescript
tell application id "com.mitchellh.ghostty"
    set t to new tab in window 1
    set name override of t to "Build"
    select tab (tab 2 of window 1)
    close tab (tab 2 of window 1)
end tell
```

## Verified on

- MacBook Pro 16-inch 2019 (`MacBookPro16,1`), Intel, macOS 26.7.3.
- Zig 0.17.0, Command Line Tools 26.6 (Swift 6.3.3), no full Xcode.
- CI rebuild after the 2026-12-10 rebase: `macos-15-intel`, Xcode 26.3,
  Zig 0.17.0 (run `48546456766`, 31m07s).
- `NSTouchBar.isVisible == true` while a terminal window is key.
- Tab strip count/titles/selection matched the native tab group through
  creation, rename (including a background tab), close, reorder, and switching.
- New Tab and New Window Touch Bar buttons created the expected native tab /
  window through Ghostty's own actions.
- Two windows with independent tab lists, each showing its own strip.
- Shortcut popover: `NSPopoverTouchBarItem` with `showsCloseButton == true`,
  four items (three commands plus Add), popover bar visible.
- Executing commands typed into the focused surface: a plain command echoed its
  marker, and a command with a custom working directory printed `/tmp` from a
  subshell while the shell prompt stayed in `~`.
- A command with `requiresConfirmation` showed the alert and did not run until
  confirmed.
- Command store unit test: add, rename, reorder, delete, save, reload, optional
  fields preserved.

## Known limitations

- The strip has a fixed 500 pt width. This avoids layout churn while tabs are
  added or removed; it does not grow beyond that and relies on scrubber
  scrolling for long lists.
- No Touch Bar customization palette (`customizationIdentifier` is not set).
  The item set is intentionally fixed.
- The shortcut popover strip has a fixed width and scrolls; it does not page.
- Multi-line commands are pasted as a block and then submitted with one Enter,
  which is how a shell treats a pasted multi-line command.
- Touch Bar screenshots are not possible: macOS protects the Touch Bar
  framebuffer, so `screencapture` returns black even when the bar is visible.
  Verification during development used AppKit runtime introspection plus the
  physical Touch Bar.
- The app must be built for macOS 13.0+ (upstream minimum); the Touch Bar API
  usage is macOS 10.12.2+.

## Staying in sync with upstream

The fork keeps all feature code in new files plus a handful of lines in two
existing Swift files. To update:

```bash
# This clone uses origin = ghostty-org/ghostty (upstream),
# fork = Melieahs/ghostty. Add whichever remote is missing.
git fetch origin
git rebase origin/main
```

After rebuilding and re-running the checklist below:

```bash
git push --force-with-lease fork feature/macos-touchbar
git checkout main
git merge --ff-only feature/macos-touchbar
git push fork main
```

When the upstream version changes, also update `VERSION` in
`.github/workflows/build-macos.yml` (for example `1.4.2-touchbar`) and the
matching file names in this document; the app display name stays `Ghostty`.

Last verified: rebased onto `2f1c682bc` (2026-12-09) on 2026-12-10, with no
conflicts and a clean CI rebuild. Upstream renamed the static library to
`libghostty-internal.a`; `build-without-xcode.sh` now accepts either that name
or the old `libghostty.a`.

Expected conflicts are limited to `TerminalController.swift`,
`BaseTerminalController.swift` and `AppDelegate.swift`, at the small
integration points listed above.
The `macos/Sources/Features/TouchBar/` directory is independent of upstream
and normally rebases cleanly. After a rebase, rebuild and repeat the checklist
in "Testing Touch Bar behavior".

If upstream ever adds its own Touch Bar support, prefer replacing this
module with upstream's implementation rather than merging the two.
