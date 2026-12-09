import AppKit
import PrismEditor

/// How the app looks, in one place: one face, one accent, small chrome
/// around large text, hairlines rather than boxes.
enum Look {
    /// The text's size: the writing is what is large.
    static var textSize: CGFloat {
        let size = UserDefaults.standard.double(forKey: "TextSize")
        return size > 0 ? CGFloat(size) : 15
    }
    /// The widest a card's words run.
    static let measure: CGFloat = 680
    /// Room either side of the column, at the least.
    static let gutter: CGFloat = 48
    /// Room above a card's title, and under its foot.
    static let cardPad: CGFloat = 26

    static var paper: NSColor { .textBackgroundColor }
    static var text: NSColor { .labelColor }
    static var secondary: NSColor { .secondaryLabelColor }
    static var faint: NSColor { .tertiaryLabelColor }
    static var rule: NSColor { .separatorColor }
    static var accent: NSColor { .controlAccentColor }

    /// A card's title: the note's own name, or the day.
    static var titleFont: NSFont { .systemFont(ofSize: (textSize * 1.33).rounded(), weight: .semibold) }
    /// What is said about a card: its foot, its counts.
    static let small = NSFont.systemFont(ofSize: 12)
    static let chrome = NSFont.systemFont(ofSize: 13)

    static var theme: EditorTheme {
        var theme = EditorTheme.system(size: textSize)
        theme.background = paper
        return theme
    }
}

/// A view whose y grows downwards, as text's does.
class FlippedView: NSView {
    override var isFlipped: Bool { true }
}
