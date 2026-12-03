import AppKit
import SwiftUI

/// Owns the "Touch Bar Commands" management window.
///
/// The window is created lazily the first time it is shown and kept alive so
/// reopening it restores the previous selection and frame.
@MainActor
final class ShortcutCommandsWindowController: NSWindowController {
    static let shared = ShortcutCommandsWindowController()

    private init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 820, height: 520),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Touch Bar Commands"
        window.contentViewController = NSHostingController(
            rootView: ShortcutCommandsSettingsView(store: .shared)
        )
        window.minSize = NSSize(width: 760, height: 460)
        window.isReleasedWhenClosed = false
        window.setFrameAutosaveName("GhosttyShortcutCommandsWindow")

        super.init(window: window)
        window.center()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func show() {
        NSApp.activate(ignoringOtherApps: true)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }
}
