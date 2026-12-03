import AppKit
import Combine
import GhosttyKit

/// The expanded Touch Bar shown by the shortcut-command popover.
///
/// The system provides the leading X close button (`showsCloseButton = true`)
/// and the popover animation. This class only supplies a single, horizontally
/// scrolling row of compact command items plus an "Add" item.
@MainActor
final class ShortcutCommandsPopoverBar: NSObject {
    private enum Entry {
        case command(ShortcutCommand)
        case add
    }

    private static let barItemIdentifier = NSTouchBarItem.Identifier(
        "com.mitchellh.ghostty.touchbar.shortcut-commands.list"
    )
    private static let commandItemIdentifier = NSUserInterfaceItemIdentifier(
        "com.mitchellh.ghostty.touchbar.shortcut-command"
    )
    private static let addItemIdentifier = NSUserInterfaceItemIdentifier(
        "com.mitchellh.ghostty.touchbar.shortcut-command.add"
    )

    /// The bar shown while the popover is expanded.
    let touchBar = NSTouchBar()

    private weak var controller: TerminalController?
    private weak var popoverItem: NSPopoverTouchBarItem?
    private let store: ShortcutCommandStore

    private let strip: ShortcutCommandsStripView
    private let scrubber = NSScrubber()
    private let flowLayout = NSScrubberFlowLayout()
    private var entries: [Entry] = []
    private var itemWidths: [CGFloat] = []
    private var storeCancellable: AnyCancellable?

    init(controller: TerminalController, popoverItem: NSPopoverTouchBarItem) {
        self.controller = controller
        self.popoverItem = popoverItem
        self.store = .shared
        self.strip = ShortcutCommandsStripView()

        super.init()

        touchBar.delegate = self
        touchBar.defaultItemIdentifiers = [Self.barItemIdentifier]

        flowLayout.itemSize = NSSize(width: 100, height: ShortcutCommandsStripView.height)
        flowLayout.itemSpacing = 2

        scrubber.translatesAutoresizingMaskIntoConstraints = false
        scrubber.scrubberLayout = flowLayout
        scrubber.dataSource = self
        scrubber.delegate = self
        scrubber.mode = .free
        scrubber.isContinuous = false
        scrubber.showsAdditionalContentIndicators = true
        scrubber.selectionBackgroundStyle = .roundedBackground
        scrubber.backgroundColor = .clear
        scrubber.register(
            ShortcutCommandItemView.self,
            forItemIdentifier: Self.commandItemIdentifier
        )
        scrubber.register(
            ShortcutCommandItemView.self,
            forItemIdentifier: Self.addItemIdentifier
        )

        strip.addSubview(scrubber)
        NSLayoutConstraint.activate([
            scrubber.leadingAnchor.constraint(equalTo: strip.leadingAnchor),
            scrubber.trailingAnchor.constraint(equalTo: strip.trailingAnchor),
            scrubber.topAnchor.constraint(equalTo: strip.topAnchor),
            scrubber.bottomAnchor.constraint(equalTo: strip.bottomAnchor),
        ])

        rebuild()

        // Editing commands in the settings window updates the open popover
        // immediately.
        storeCancellable = store.$commands.sink { [weak self] _ in
            self?.rebuild()
        }
    }

    // MARK: Collapsed representation

    /// The button shown at the right edge of the main Touch Bar.
    static func makeCollapsedRepresentation(
        target: NSPopoverTouchBarItem
    ) -> NSView {
        let configuration = NSImage.SymbolConfiguration(pointSize: 16, weight: .regular)
        let image = NSImage(
            systemSymbolName: "bolt.fill",
            accessibilityDescription: "Shortcut Commands"
        )?.withSymbolConfiguration(configuration)
        image?.isTemplate = true

        let button = NSButton(
            image: image ?? NSImage(size: NSSize(width: 16, height: 16)),
            target: target,
            action: #selector(NSPopoverTouchBarItem.showPopover(_:))
        )
        // The default NSButton title reserves width on the Touch Bar even
        // when only the image is visible, so clear it and keep the button
        // compact like the surrounding system controls.
        button.title = ""
        button.bezelStyle = .rounded
        button.imagePosition = .imageOnly
        button.toolTip = "Shortcut Commands"
        button.setAccessibilityLabel("Shortcut Commands")
        return button
    }

    // MARK: Data

    private func rebuild() {
        entries = store.commands.map { .command($0) } + [.add]
        itemWidths = entries.map { entry in
            switch entry {
            case .command(let command):
                let title = command.title.isEmpty ? "Untitled" : command.title
                return ShortcutCommandItemView.width(for: title)
            case .add:
                return ShortcutCommandItemView.width(for: "Add")
            }
        }

        scrubber.reloadData()
        // Programmatic selection changes do not call the delegate, so this
        // just clears any highlight left over from the previous list.
        scrubber.selectedIndex = -1
    }

    // MARK: Execution

    private func perform(_ command: ShortcutCommand) {
        guard let controller, let window = controller.window else { return }
        dismiss()

        // The popover belongs to the key window, so this is the surface the
        // user is looking at. If it disappeared between opening the popover
        // and tapping the command, bail out rather than guessing.
        guard let surfaceView = controller.focusedSurface,
              let surface = surfaceView.surfaceModel else {
            NSSound.beep()
            return
        }

        let text = Self.shellText(for: command)
        guard !text.isEmpty else {
            NSSound.beep()
            return
        }

        let send = {
            surface.sendText(text)
            surface.sendKeyEvent(Ghostty.Input.KeyEvent(
                synthesizing: .enter,
                action: .press,
                mods: [],
                translationMods: surface.keyTranslationMods([])
            ))
        }

        guard command.requiresConfirmation else {
            send()
            return
        }

        let alert = NSAlert()
        alert.messageText = "Run “\(command.title)”?"
        alert.informativeText = text
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Run")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { response in
            guard response == .alertFirstButtonReturn else { return }
            send()
        }
    }

    private func openManager() {
        dismiss()
        ShortcutCommandsWindowController.shared.show()
    }

    private func dismiss() {
        popoverItem?.dismissPopover(nil)
    }

    /// The exact text typed into the terminal for a command.
    ///
    /// With a working directory we run inside a subshell so the user's shell
    /// keeps its own working directory, environment, and history. The
    /// directory is single-quoted with embedded quotes escaped; the user's
    /// command text is sent as-is, never re-quoted or interpolated into
    /// another shell invocation.
    static func shellText(for command: ShortcutCommand) -> String {
        var text = command.command
            .trimmingCharacters(in: .newlines)

        guard !text.isEmpty else { return "" }

        if let workingDirectory = command.workingDirectory?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !workingDirectory.isEmpty {
            text = "( cd -- \(shellQuote(workingDirectory)) && \(text) )"
        }

        return text
    }

    /// Single-quote a path for POSIX shells.
    static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

// MARK: - NSTouchBarDelegate

extension ShortcutCommandsPopoverBar: NSTouchBarDelegate {
    func touchBar(
        _ touchBar: NSTouchBar,
        makeItemForIdentifier identifier: NSTouchBarItem.Identifier
    ) -> NSTouchBarItem? {
        guard identifier == Self.barItemIdentifier else { return nil }

        let item = NSCustomTouchBarItem(identifier: identifier)
        item.customizationLabel = "Shortcut Commands"
        item.view = strip
        return item
    }
}

// MARK: - NSScrubberDataSource

extension ShortcutCommandsPopoverBar: NSScrubberDataSource {
    func numberOfItems(for scrubber: NSScrubber) -> Int {
        entries.count
    }

    func scrubber(
        _ scrubber: NSScrubber,
        viewForItemAt index: Int
    ) -> NSScrubberItemView {
        switch entries[index] {
        case .command(let command):
            let view = scrubber.makeItem(
                withIdentifier: Self.commandItemIdentifier,
                owner: self
            ) as! ShortcutCommandItemView
            view.configure(icon: command.icon, title: command.title)
            return view

        case .add:
            let view = scrubber.makeItem(
                withIdentifier: Self.addItemIdentifier,
                owner: self
            ) as! ShortcutCommandItemView
            view.configure(icon: "plus", title: "Add")
            return view
        }
    }
}

// MARK: - NSScrubberDelegate

extension ShortcutCommandsPopoverBar: NSScrubberDelegate {
    func scrubber(_ scrubber: NSScrubber, didSelectItemAt index: Int) {
        guard entries.indices.contains(index) else { return }

        // Clear the selection immediately: these items behave like buttons,
        // not like a persistent selection.
        scrubber.selectedIndex = -1

        switch entries[index] {
        case .command(let command):
            perform(command)
        case .add:
            openManager()
        }
    }
}

// MARK: - NSScrubberFlowLayoutDelegate

extension ShortcutCommandsPopoverBar: @preconcurrency NSScrubberFlowLayoutDelegate {
    func scrubber(
        _ scrubber: NSScrubber,
        layout: NSScrubberFlowLayout,
        sizeForItemAt index: Int
    ) -> NSSize {
        let width = itemWidths.indices.contains(index) ? itemWidths[index] : 80
        return NSSize(width: width, height: ShortcutCommandsStripView.height)
    }
}

// MARK: - Strip view

/// Hosts the scrolling command row. The width is fixed so the popover content
/// never reflows when commands are added or removed; long lists scroll.
@MainActor
final class ShortcutCommandsStripView: NSView {
    static let height: CGFloat = 30
    static let width: CGFloat = 580

    override var intrinsicContentSize: NSSize {
        NSSize(width: Self.width, height: Self.height)
    }
}

// MARK: - Item view

/// One compact command button in the popover: an SF Symbol followed by the
/// short title, vertically centered in the normal 30 point Touch Bar height.
@MainActor
final class ShortcutCommandItemView: NSScrubberItemView {
    private static let iconSize: CGFloat = 15
    private static let fontSize: CGFloat = 13
    private static let horizontalPadding: CGFloat = 22
    private static let minimumWidth: CGFloat = 54
    private static let maximumWidth: CGFloat = 180

    private let iconView = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private let stack = NSStackView()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configure()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configure()
    }

    private func configure() {
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.imageScaling = .scaleProportionallyDown
        iconView.contentTintColor = .labelColor

        label.font = .systemFont(ofSize: Self.fontSize)
        label.textColor = .labelColor
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1

        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(iconView)
        stack.addArrangedSubview(label)
        addSubview(stack)

        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 8),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8),
        ])
    }

    override var isHighlighted: Bool {
        didSet { alphaValue = isHighlighted ? 0.6 : 1.0 }
    }

    func configure(icon: String, title: String) {
        let configuration = NSImage.SymbolConfiguration(
            pointSize: Self.iconSize,
            weight: .regular
        )
        // Unknown SF Symbol names fall back to the generic terminal icon so
        // every command still has a visible glyph in the popover.
        let symbolName = icon.isEmpty ? "terminal" : icon
        let image = (NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)
            ?? NSImage(systemSymbolName: "terminal", accessibilityDescription: nil))?
            .withSymbolConfiguration(configuration)
        image?.isTemplate = true
        iconView.image = image
        iconView.isHidden = image == nil

        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        label.stringValue = trimmed.isEmpty ? "Untitled" : trimmed
    }

    static func width(for title: String) -> CGFloat {
        let font = NSFont.systemFont(ofSize: fontSize)
        let textWidth = (title as NSString).size(withAttributes: [.font: font]).width
        let width = ceil(textWidth) + iconSize + 6 + horizontalPadding
        return min(max(width, minimumWidth), maximumWidth)
    }
}
