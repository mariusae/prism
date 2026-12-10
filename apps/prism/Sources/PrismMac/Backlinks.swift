import AppKit
import PrismKit

/// The sheet of paper a note's card is: its fill a shade lighter than the
/// page it lies on, its corners round, a soft shadow under it.
final class CardSurface: NSView {
    var fill: NSColor = .textBackgroundColor { didSet { needsDisplay = true } }
    static let radius: CGFloat = 12
    /// Room above and below a card, in its block: half the space between two.
    static let spacing: CGFloat = 7
    /// How far a card reaches past the text column on either side.
    static let outset: CGFloat = 14

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = Self.radius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = false
        shadow = NSShadow()
        layer?.shadowOpacity = 1
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = fill.cgColor
            let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            layer?.shadowColor = NSColor.black.withAlphaComponent(dark ? 0.35 : 0.07).cgColor
            layer?.borderWidth = dark ? 1 : 0
            layer?.borderColor = NSColor.white.withAlphaComponent(0.06).cgColor
        }
        layer?.shadowRadius = 5
        layer?.shadowOffset = CGSize(width: 0, height: -1)
    }

    override func layout() {
        super.layout()
        layer?.shadowPath = CGPath(roundedRect: bounds, cornerWidth: Self.radius, cornerHeight: Self.radius, transform: nil)
    }

    /// A block's card, about the text column in it.
    static func frame(column: NSRect, in bounds: NSRect) -> NSRect {
        NSRect(x: column.minX - outset, y: spacing, width: column.width + 2 * outset, height: max(0, bounds.height - 2 * spacing))
    }
}

/// A heading's words in a column: small capitals, spaced, and how many
/// beside them on a pill, when there are any.
final class ColumnLabel: NSView {
    private let label = NSTextField(labelWithString: "")
    private let pill = NSView()
    private let number = NSTextField(labelWithString: "")
    var metrics: OutlineMetrics { didSet { style() } }
    private var title: String
    /// How many: none shown while nil or naught.
    var count: Int? { didSet { if count != oldValue { style() } } }

    override var isFlipped: Bool { true }

    init(_ title: String, metrics: OutlineMetrics) {
        self.title = title
        self.metrics = metrics
        super.init(frame: .zero)
        pill.wantsLayer = true
        number.alignment = .center
        pill.addSubview(number)
        addSubview(label)
        addSubview(pill)
        style()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private var size: CGFloat { round(metrics.fontSize * 0.68) }

    private func style() {
        let typography = metrics.typography
        label.attributedStringValue = NSAttributedString(string: title.uppercased(), attributes: [
            .font: Typography.font(typography.headingFamily, face: typography.headingFace, size: size, weight: .semibold),
            .foregroundColor: Ink.secondary, .kern: 1.0,
        ])
        let centred = NSMutableParagraphStyle()
        centred.alignment = .center
        number.attributedStringValue = NSAttributedString(string: count.map(String.init) ?? "", attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: .semibold),
            .foregroundColor: Ink.secondary, .paragraphStyle: centred,
        ])
        pill.isHidden = (count ?? 0) == 0
        needsLayout = true
        needsDisplay = true
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: ceil(label.intrinsicContentSize.height) + 4)
    }

    override func layout() {
        super.layout()
        let labelSize = label.intrinsicContentSize
        let height = ceil(labelSize.height) + 4
        // Room for the last letter's spacing too, which the label leaves out.
        let width = ceil(label.attributedStringValue.size().width) + 6
        label.frame = NSRect(x: 0, y: 2, width: width, height: ceil(labelSize.height))
        let numberSize = number.intrinsicContentSize
        let pillWidth = max(height, ceil(numberSize.width) + 12)
        pill.frame = NSRect(x: label.frame.maxX + 2, y: 0, width: pillWidth, height: height)
        // Across the whole pill, centred: a label's own inset sets a
        // narrow one's figures off to the right.
        number.frame = NSRect(x: 0, y: ((height - ceil(numberSize.height)) / 2).rounded(), width: pillWidth, height: ceil(numberSize.height))
        pill.layer?.cornerRadius = height / 2
    }

    override func updateLayer() {
        super.updateLayer()
        effectiveAppearance.performAsCurrentDrawingAppearance { pill.layer?.backgroundColor = Ink.rule.cgColor }
    }

    override var wantsUpdateLayer: Bool { true }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

/// Over a note's backlinks, under the note: room, no more — the cards say
/// what they are.
final class InlineBacklinksHeader: NSView, ColumnBlock {
    private let metrics: OutlineMetrics

    override var isFlipped: Bool { true }

    init(count: Int, metrics: OutlineMetrics) {
        self.metrics = metrics
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel("Linked from \(count) \(count == 1 ? "note" : "notes")")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func desiredHeight(width: CGFloat) -> CGFloat { round(metrics.fontSize * 1.6) }
}

/// The rows a place in a note is under, over it: the way to it, each step
/// a row's words, `›` between.
final class PlaceTrail: NSView {
    var onClick: ((_ newColumn: Bool) -> Void)?
    private let label = NSTextField(labelWithString: "")

    override var isFlipped: Bool { true }

    init(steps: [String], face: Typeface, size: CGFloat) {
        super.init(frame: .zero)
        let text = NSMutableAttributedString()
        let font = face.font(size: round(size * 0.8), weight: .medium)
        for (i, step) in steps.enumerated() {
            if i > 0 { text.append(NSAttributedString(string: "  ›  ", attributes: [.font: font, .foregroundColor: Ink.faint])) }
            text.append(NSAttributedString(string: step, attributes: [.font: font, .foregroundColor: Ink.secondary]))
        }
        label.attributedStringValue = text
        label.lineBreakMode = .byTruncatingTail
        addSubview(label)
        toolTip = "Open “\(steps.first ?? "")” (⌘-click: beside)"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    var height: CGFloat { ceil(label.intrinsicContentSize.height) + 2 }

    override func layout() {
        super.layout()
        label.frame = NSRect(x: 0, y: 1, width: bounds.width, height: ceil(label.intrinsicContentSize.height))
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) { onClick?(event.modifierFlags.contains(.command)) }
}

/// A note that links to another: its name — a click opens it, ⌘-click
/// beside — and the places it links from, each a row with what is under
/// it, written in here and so in that note.
final class BacklinkBlock: NSView, ColumnBlock {
    let path: String
    /// What each place in it is called, counted: a link.
    private let unit: String
    private let name: String
    private let title = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")
    /// Each place it links from: the way to it, and it, written in here.
    private let places: [(trail: PlaceTrail?, editor: EditorHost)]
    var editors: [EditorHost] { places.map(\.editor) }
    private let metrics: OutlineMetrics
    private let disclosure = NSButton()
    private let card = CardSurface()
    private let linkCount: String?
    var onOpen: ((_ newColumn: Bool) -> Void)?
    /// Folded or unfolded: told, to remember it and lay the column out again.
    var onFold: ((Bool) -> Void)?
    /// Its links hidden, its name alone shown.
    private(set) var folded: Bool

    override var isFlipped: Bool { true }

    /// `places`: the places it links from, each with the rows it is under.
    init(path: String, places: [(trail: [String], editor: EditorHost)], name: String, detail: String?, folded: Bool, unit: String = "link",
         metrics: OutlineMetrics, face: Typeface) {
        self.path = path
        self.unit = unit
        self.name = name
        self.metrics = metrics
        self.folded = folded
        linkCount = detail
        self.places = places.map { place in
            (place.trail.isEmpty ? nil : PlaceTrail(steps: place.trail, face: face, size: metrics.fontSize), place.editor)
        }
        super.init(frame: .zero)
        card.fill = Ink.card
        addSubview(card)
        let typography = metrics.typography
        title.stringValue = name
        title.font = Typography.font(typography.headingFamily, face: typography.headingFace,
                                     size: round(metrics.fontSize * 1.08), weight: .semibold)
        title.textColor = Ink.text
        title.lineBreakMode = .byTruncatingTail
        title.toolTip = "Open “\(name)” (⌘-click: beside)"
        self.detail.stringValue = detail ?? ""
        self.detail.font = Typography.font(typography.bodyFamily, face: typography.bodyFace, size: round(metrics.fontSize * 0.82))
        self.detail.textColor = Ink.secondary
        addSubview(title)
        addSubview(self.detail)
        for place in self.places {
            if let trail = place.trail {
                trail.onClick = { [weak self] newColumn in self?.onOpen?(newColumn) }
                addSubview(trail)
            }
            addSubview(place.editor)
        }
        disclosure.isBordered = false
        disclosure.imagePosition = .imageOnly
        disclosure.contentTintColor = Ink.faint
        disclosure.target = self
        disclosure.action = #selector(toggle)
        addSubview(disclosure)
        showFolded()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    @objc private func toggle() {
        folded.toggle()
        showFolded()
        onFold?(folded)
    }

    /// Shows it folded, or open: the chevron, the links, and — folded — how
    /// many links there are, beside its name.
    private func showFolded() {
        disclosure.image = NSImage(systemSymbolName: folded ? "chevron.right" : "chevron.down", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: round(metrics.fontSize * 0.62), weight: .semibold))
        disclosure.toolTip = folded ? "Show the links" : "Hide the links"
        for place in places {
            place.trail?.isHidden = folded
            place.editor.isHidden = folded
        }
        let count = max(places.count, 1)
        detail.stringValue = folded ? [linkCount, "\(count) \(count == 1 ? unit : unit + "s")"].compactMap { $0 }.joined(separator: " · ")
            : linkCount ?? ""
        needsLayout = true
    }

    private func column(_ width: CGFloat) -> NSRect {
        let column = min(metrics.columnWidth, width - 48)
        return NSRect(x: ((width - column) / 2).rounded(), y: 0, width: column, height: 0)
    }

    private var top: CGFloat { round(metrics.fontSize * 1.4) }
    private var titleHeight: CGFloat { ceil(title.intrinsicContentSize.height) }
    private var spacing: CGFloat { round(metrics.fontSize * 0.5) }

    func desiredHeight(width: CGFloat) -> CGFloat {
        var height = top + titleHeight + spacing
        if !folded {
            for place in places {
                if let trail = place.trail { height += trail.height + 2 }
                height += place.editor.height - EditorHost.inset + spacing
            }
        }
        return height + round(metrics.fontSize * (folded ? 0.3 : 0.8)) + CardSurface.spacing + 8
    }

    override func layout() {
        super.layout()
        let column = column(bounds.width)
        card.frame = CardSurface.frame(column: column, in: bounds)
        let x = column.minX + metrics.indent - 2
        let chevron = round(metrics.fontSize * 1.2)
        disclosure.frame = NSRect(x: x - chevron - 4, y: top + round((titleHeight - chevron) / 2), width: chevron, height: chevron)
        let detailWidth = ceil(detail.intrinsicContentSize.width) + 4
        title.frame = NSRect(x: x, y: top, width: max(40, column.maxX - x - detailWidth - 8), height: titleHeight)
        let size = title.attributedStringValue.size()
        let detailHeight = ceil(detail.intrinsicContentSize.height)
        detail.frame = NSRect(x: min(title.frame.maxX, x + ceil(size.width) + 10), y: title.frame.maxY - detailHeight - 1,
                              width: detailWidth, height: detailHeight)
        var y = top + titleHeight + spacing
        for place in places where !folded {
            if let trail = place.trail {
                trail.frame = NSRect(x: x, y: y, width: column.maxX - x, height: trail.height)
                y += trail.height + 2
            }
            let height = place.editor.height
            place.editor.frame = NSRect(x: column.minX, y: y - EditorHost.inset, width: column.width, height: height)
            y += height - EditorHost.inset + spacing
        }
    }

    override func mouseUp(with event: NSEvent) {
        if title.frame.contains(convert(event.locationInWindow, from: nil)) {
            onOpen?(event.modifierFlags.contains(.command))
        }
    }
}
