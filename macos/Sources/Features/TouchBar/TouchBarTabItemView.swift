import AppKit

/// A single tab in the Touch Bar tab strip.
///
/// This is a stock `NSScrubberTextItemView` so text rendering, truncation,
/// and the selection decorations all come from AppKit. We only adjust the
/// font weight so the selected tab is readable at a glance on top of the
/// system selection outline.
@MainActor
final class TouchBarTabItemView: NSScrubberTextItemView {
    /// The point size used by the Touch Bar tab labels.
    static let fontSize: CGFloat = 13

    /// The horizontal padding added around the measured label width.
    private static let horizontalPadding: CGFloat = 24

    /// The minimum and maximum width of a single tab item.
    private static let minimumWidth: CGFloat = 60
    private static let maximumWidth: CGFloat = 160

    override var isSelected: Bool {
        didSet { updateAppearance() }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configureTextField()
        updateAppearance()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configureTextField()
        updateAppearance()
    }

    private func configureTextField() {
        textField.alignment = .center
        textField.lineBreakMode = .byTruncatingTail
        textField.maximumNumberOfLines = 1
        textField.font = .systemFont(ofSize: Self.fontSize)
        textField.textColor = .labelColor
    }

    private func updateAppearance() {
        textField.font = .systemFont(
            ofSize: Self.fontSize,
            weight: isSelected ? .semibold : .regular
        )
        textField.textColor = isSelected ? .labelColor : .secondaryLabelColor
    }

    /// The width this tab needs to display `title` without truncation.
    ///
    /// The semibold font is measured because that is the widest state the
    /// label can be in, so selecting a tab never changes its width.
    static func width(for title: String) -> CGFloat {
        let font = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
        let textWidth = (title as NSString).size(withAttributes: [.font: font]).width
        return min(max(ceil(textWidth) + horizontalPadding, minimumWidth), maximumWidth)
    }
}
