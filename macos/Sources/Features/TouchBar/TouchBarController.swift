import AppKit

/// Owns the `NSTouchBar` for one Ghostty terminal window.
///
/// Each `TerminalController` has its own `TouchBarController`. That is what
/// makes native tab groups in different windows show independent tab lists:
/// the bar is attached to the window, and the tab list is read from that
/// window's `tabbedWindows` at refresh time.
///
/// The implementation only uses stock AppKit controls:
///
///   - `NSCustomTouchBarItem` + `NSButton` for New Window / New Tab
///   - `NSCustomTouchBarItem` + `NSScrubber` for the tab list
///   - SF Symbols for the button artwork
///
/// All window and tab operations are the same Ghostty actions used by the
/// menu bar and keybindings (`new_window`, `new_tab`). No window management is
/// reimplemented here.
@MainActor
final class TouchBarController: NSObject {
    private enum Identifier {
        static let newWindow = NSTouchBarItem.Identifier(
            "com.mitchellh.ghostty.touchbar.new-window"
        )
        static let newTab = NSTouchBarItem.Identifier(
            "com.mitchellh.ghostty.touchbar.new-tab"
        )
        static let tabs = NSTouchBarItem.Identifier(
            "com.mitchellh.ghostty.touchbar.tabs"
        )
        static let shortcuts = NSTouchBarItem.Identifier(
            "com.mitchellh.ghostty.touchbar.shortcuts"
        )
    }

    private weak var controller: TerminalController?
    private let touchBar = NSTouchBar()
    private let tabStrip = TouchBarTabStripView()
    private var shortcutPopoverBar: ShortcutCommandsPopoverBar?
    private var isAttached = false

    /// The terminal controller this bar belongs to. The shortcut popover uses
    /// it to run commands in the focused surface of this exact window.
    var terminalController: TerminalController? { controller }

    init(controller: TerminalController) {
        self.controller = controller
        super.init()

        touchBar.delegate = self
        // The shortcuts popover is last, after the flexible space, so it
        // sits at the right edge of the Touch Bar.
        touchBar.defaultItemIdentifiers = [
            Identifier.newWindow,
            Identifier.newTab,
            .fixedSpaceSmall,
            Identifier.tabs,
            .flexibleSpace,
            Identifier.shortcuts,
        ]

        tabStrip.onSelect = { window in
            // Selecting a tab is exactly what the native tab bar does:
            // make the window key, which also selects it in its tab group.
            window.makeKeyAndOrderFront(nil)
        }
    }

    /// Attach the bar to the window. Safe to call more than once.
    func attach(to window: NSWindow) {
        guard !isAttached else { return }
        isAttached = true
        window.touchBar = touchBar
        refresh()
    }

    /// Re-read the window's tabs and update the strip.
    ///
    /// This never replaces the `NSTouchBar` or its items, so tab creation,
    /// closing, renaming, reordering, and switching do not rebuild the bar.
    func refresh() {
        guard let window = controller?.window else { return }

        let windows = window.tabbedWindows ?? [window]

        // The tab group's selected window is authoritative even while the
        // app is inactive (when no window is key). Only consult the tab group
        // when there is more than one tab, because touching `tabGroup` on a
        // lone window materializes AppKit's tab machinery unnecessarily.
        let selected: NSWindow
        if windows.count > 1 {
            selected = window.tabGroup?.selectedWindow ?? window
        } else {
            selected = window
        }

        tabStrip.update(windows: windows, selected: selected)
    }

    // MARK: Actions

    @objc private func newWindow(_ sender: Any?) {
        guard let controller,
              let surface = controller.focusedSurface?.surface else { return }
        controller.ghostty.newWindow(surface: surface)
    }

    @objc private func newTab(_ sender: Any?) {
        guard let controller,
              let surface = controller.focusedSurface?.surface else { return }
        controller.ghostty.newTab(surface: surface)
    }

    // MARK: Item Construction

    private func makeButtonItem(
        identifier: NSTouchBarItem.Identifier,
        symbolNames: [String],
        label: String,
        action: Selector
    ) -> NSCustomTouchBarItem {
        let item = NSCustomTouchBarItem(identifier: identifier)
        item.customizationLabel = label

        let button = NSButton(image: Self.symbolImage(symbolNames), target: self, action: action)
        button.bezelStyle = .rounded
        button.imagePosition = .imageOnly
        button.setAccessibilityLabel(label)
        item.view = button

        return item
    }

    private static func symbolImage(_ names: [String]) -> NSImage {
        let configuration = NSImage.SymbolConfiguration(pointSize: 15, weight: .regular)
        for name in names {
            if let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                .withSymbolConfiguration(configuration) {
                image.isTemplate = true
                return image
            }
        }

        // Every symbol used here exists on the supported deployment targets,
        // but returning an empty image keeps this from crashing if Apple ever
        // renames one of them.
        return NSImage(size: NSSize(width: 15, height: 15))
    }
}

// MARK: - NSTouchBarDelegate

extension TouchBarController: NSTouchBarDelegate {
    func touchBar(
        _ touchBar: NSTouchBar,
        makeItemForIdentifier identifier: NSTouchBarItem.Identifier
    ) -> NSTouchBarItem? {
        switch identifier {
        case Identifier.newWindow:
            return makeButtonItem(
                identifier: identifier,
                symbolNames: ["macwindow.badge.plus", "plus.rectangle.on.rectangle"],
                label: "New Window",
                action: #selector(newWindow)
            )

        case Identifier.newTab:
            return makeButtonItem(
                identifier: identifier,
                symbolNames: ["plus"],
                label: "New Tab",
                action: #selector(newTab)
            )

        case Identifier.tabs:
            let item = NSCustomTouchBarItem(identifier: identifier)
            item.customizationLabel = "Tabs"
            item.view = tabStrip
            return item

        case Identifier.shortcuts:
            guard let controller else { return nil }

            let item = NSPopoverTouchBarItem(identifier: identifier)
            item.customizationLabel = "Shortcut Commands"
            item.collapsedRepresentationLabel = "Shortcut Commands"

            // The popover entry must never be dropped when the bar is full;
            // the tab strip is the item that should give up space.
            item.visibilityPriority = .high

            // AppKit draws the native X close button at the leading edge of
            // the popover; never add a closing control on the trailing side.
            item.showsCloseButton = true

            let bar = ShortcutCommandsPopoverBar(
                controller: controller,
                popoverItem: item
            )
            item.popoverTouchBar = bar.touchBar
            item.collapsedRepresentation = ShortcutCommandsPopoverBar
                .makeCollapsedRepresentation(target: item)

            // Keep the bar alive for as long as the item is in use. The
            // NSTouchBar delegate creates this item once per window.
            shortcutPopoverBar = bar

            return item

        default:
            return nil
        }
    }
}

// MARK: - Helpers

extension TouchBarController {
    /// Refresh the Touch Bar of the window that owns `window`'s tab group.
    ///
    /// Tab titles are stored on each individual `NSWindow`, but only the key
    /// window's Touch Bar is visible. When a background tab is renamed, this
    /// finds the visible bar and refreshes it.
    static func refreshTabBar(for window: NSWindow?) {
        guard let window else { return }

        // Every tab in a native tab group has its own window (and its own
        // Touch Bar). Refresh all of them so a rename never leaves a stale
        // title on a tab that is not selected right now.
        let windows = window.tabbedWindows ?? [window]
        for candidate in windows {
            guard let controller = candidate.windowController as? TerminalController else {
                continue
            }
            controller.touchBarController.refresh()
        }
    }
}
