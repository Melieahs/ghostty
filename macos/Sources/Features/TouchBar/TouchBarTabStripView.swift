import AppKit

/// The horizontally scrolling list of tabs shown inside the Touch Bar.
///
/// The strip is a stock `NSScrubber` (the control Apple designed for the
/// Touch Bar), so free scrolling, the fade indicators at either end, and the
/// selection outline are all system-provided. Only the tab item views are
/// ours, and those are stock `NSScrubberTextItemView`s with a title.
@MainActor
final class TouchBarTabStripView: NSView {
    /// The fixed width of the strip. Keeping this constant means adding or
    /// removing a tab never changes the layout of the rest of the Touch Bar.
    private static let preferredWidth: CGFloat = 500

    /// The Touch Bar is 30 points tall on every MacBook Pro.
    private static let preferredHeight: CGFloat = 30

    private static let itemIdentifier = NSUserInterfaceItemIdentifier(
        "com.mitchellh.ghostty.touchbar.tab-item"
    )

    /// A tab in the strip. Windows are weak because the strip must never keep
    /// a closed window alive.
    private struct Tab {
        weak var window: NSWindow?
        let title: String
    }

    private let scrubber = NSScrubber()
    private let flowLayout = NSScrubberFlowLayout()
    private var tabs: [Tab] = []
    private var itemWidths: [CGFloat] = []

    /// Called when the user taps a tab. The window is brought to the front by
    /// the owner so all tab switching goes through AppKit's native tab group.
    var onSelect: ((NSWindow) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configureScrubber()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configureScrubber()
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: Self.preferredWidth, height: Self.preferredHeight)
    }

    private func configureScrubber() {
        flowLayout.itemSize = NSSize(width: 80, height: Self.preferredHeight)
        flowLayout.itemSpacing = 2

        scrubber.translatesAutoresizingMaskIntoConstraints = false
        scrubber.scrubberLayout = flowLayout
        scrubber.dataSource = self
        scrubber.delegate = self
        scrubber.mode = .free
        scrubber.isContinuous = false
        scrubber.showsAdditionalContentIndicators = true
        scrubber.backgroundColor = .clear
        scrubber.selectionBackgroundStyle = .outlineOverlay
        scrubber.register(
            TouchBarTabItemView.self,
            forItemIdentifier: Self.itemIdentifier
        )

        addSubview(scrubber)
        NSLayoutConstraint.activate([
            scrubber.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrubber.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrubber.topAnchor.constraint(equalTo: topAnchor),
            scrubber.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    /// Replace the displayed tabs.
    ///
    /// This is deliberately incremental: when only titles or the selection
    /// changed, existing item views are updated in place. `reloadData` is only
    /// used when the set or order of windows changed, which avoids rebuilding
    /// the Touch Bar on every title update.
    func update(windows: [NSWindow], selected: NSWindow?) {
        let newTabs = windows.map { window in
            Tab(window: window, title: Self.displayTitle(for: window))
        }
        let selectedIndex = windows.firstIndex { $0 === selected } ?? 0

        let sameWindows = newTabs.count == tabs.count &&
            zip(tabs, newTabs).allSatisfy { $0.0.window === $0.1.window }

        if sameWindows {
            let titlesChanged = zip(tabs, newTabs).contains { $0.0.title != $0.1.title }
            tabs = newTabs

            if titlesChanged {
                itemWidths = tabs.map { TouchBarTabItemView.width(for: $0.title) }
                flowLayout.invalidateLayout()
                for (index, tab) in tabs.enumerated() {
                    guard let item = scrubber.itemViewForItem(at: index) as? TouchBarTabItemView else {
                        continue
                    }
                    item.title = tab.title
                }
            }
        } else {
            tabs = newTabs
            itemWidths = tabs.map { TouchBarTabItemView.width(for: $0.title) }
            scrubber.reloadData()
        }

        setSelectedIndex(selectedIndex)
    }

    private func setSelectedIndex(_ index: Int) {
        guard index >= 0, index < tabs.count else { return }
        guard scrubber.selectedIndex != index else { return }

        scrubber.selectedIndex = index
        scrubber.scrollItem(at: index, to: .center)
    }

    private static func displayTitle(for window: NSWindow) -> String {
        let title = window.title
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty ? "Ghostty" : title
    }
}

// MARK: - NSScrubberDataSource

extension TouchBarTabStripView: NSScrubberDataSource {
    func numberOfItems(for scrubber: NSScrubber) -> Int {
        tabs.count
    }

    func scrubber(
        _ scrubber: NSScrubber,
        viewForItemAt index: Int
    ) -> NSScrubberItemView {
        let view = scrubber.makeItem(
            withIdentifier: Self.itemIdentifier,
            owner: self
        ) as! TouchBarTabItemView
        view.title = tabs[index].title
        return view
    }
}

// MARK: - NSScrubberDelegate

extension TouchBarTabStripView: NSScrubberDelegate {
    func scrubber(_ scrubber: NSScrubber, didSelectItemAt index: Int) {
        guard index >= 0, index < tabs.count, let window = tabs[index].window else {
            return
        }
        onSelect?(window)
    }
}

// MARK: - NSScrubberFlowLayoutDelegate

extension TouchBarTabStripView: @preconcurrency NSScrubberFlowLayoutDelegate {
    func scrubber(
        _ scrubber: NSScrubber,
        layout: NSScrubberFlowLayout,
        sizeForItemAt index: Int
    ) -> NSSize {
        let width = index < itemWidths.count
            ? itemWidths[index]
            : TouchBarTabItemView.width(for: "Ghostty")
        return NSSize(width: width, height: Self.preferredHeight)
    }
}
