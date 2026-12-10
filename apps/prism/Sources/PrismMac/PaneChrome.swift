import AppKit
import PrismKit

/// A pane's controls, floating on glass over its top: at the left, back and
/// forward; in the middle, what is shown — clicked, the way to go anywhere,
/// a day's ‹ › and ⌄ about it; at the right, a day's faces, what links
/// here, a warning when there is something to look at, the note's menu,
/// and, beside another pane, its ×. Tucked away, they are not there to the
/// pointer.
final class PaneChrome: NSView {
    /// The row they float in, at the pane's top.
    static let height: CGFloat = 2 * PrismWindow.barMiddle
    private static let capsule: CGFloat = 34

    var onBack: (() -> Void)?
    var onForward: (() -> Void)?
    var onFace: ((DayFace) -> Void)?
    var onLinked: (() -> Void)?
    var onMenu: ((NSView) -> Void)?
    var onClose: (() -> Void)?
    var onTitle: ((NSView) -> Void)?
    var onStep: ((Int) -> Void)?
    var onMonth: ((NSView) -> Void)?
    var onStatus: ((NSView) -> Void)?
    var onRead: (() -> Void)?

    private let left = GlassCapsule()
    private let middle = GlassCapsule()
    var titleCapsule: NSView { middle }
    private let right = GlassCapsule()
    private let back = CloseButton(symbol: "chevron.left", pointSize: 13, toolTip: "Back (⌘[)")
    private let forward = CloseButton(symbol: "chevron.right", pointSize: 13, toolTip: "Forward (⌘])")
    private let title = TitleLabel()
    private let earlier = CloseButton(symbol: "chevron.left", pointSize: 10, toolTip: "The Day Before (⌥⌘[)")
    private let later = CloseButton(symbol: "chevron.right", pointSize: 10, toolTip: "The Day After (⌥⌘])")
    private let month = CloseButton(symbol: "chevron.down", pointSize: 10, toolTip: "The Month")
    private let faces = NSSegmentedControl(images: [
        NSImage(systemSymbolName: "text.alignleft", accessibilityDescription: "Outline")!,
        NSImage(systemSymbolName: "calendar.day.timeline.left", accessibilityDescription: "Schedule")!,
    ], trackingMode: .selectOne, target: nil, action: nil)
    private let linked = NSButton()
    private let read = CloseButton(symbol: "globe", pointSize: 13, toolTip: "Read Beside (⇧⌘R)")
    private let warning = CloseButton(symbol: "exclamationmark.triangle.fill", pointSize: 12, toolTip: "")
    private let menuButton = CloseButton(symbol: "ellipsis", pointSize: 13, toolTip: "This Note")
    private let close = CloseButton(symbol: "xmark", pointSize: 11, toolTip: "Close This Pane (⌘W)")
    private(set) var isTucked = false

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { true }

    /// Room at the left: the window's buttons.
    var leading: CGFloat = 0 { didSet { needsLayout = true } }
    var canGoBack = false { didSet { back.isEnabled = canGoBack; needsLayout = true } }
    var canGoForward = false { didSet { needsLayout = true } }
    var closable = false { didSet { needsLayout = true } }
    /// A link note: its page to read.
    var canRead = false { didSet { needsLayout = true } }
    var reading = false {
        didSet {
            read.image = NSImage(systemSymbolName: reading ? "globe.americas.fill" : "globe", accessibilityDescription: "The Page")?
                .withSymbolConfiguration(.init(pointSize: 13, weight: .regular))
            read.toolTip = reading ? "Close the Reader (⇧⌘R)" : "Read Beside (⇧⌘R)"
        }
    }
    /// A day, or a week: stepped through, a month to pick from.
    var isDay = false { didSet { needsLayout = true } }
    var face: DayFace? {
        didSet {
            faces.selectedSegment = face == .schedule ? 1 : 0
            needsLayout = true
        }
    }
    var linkedCount: Int? {
        didSet {
            linked.title = linkedCount.map { "\($0)" } ?? ""
            styleLinked()
            needsLayout = true
        }
    }
    var status: String? {
        didSet {
            warning.toolTip = status
            needsLayout = true
        }
    }
    private var metrics: OutlineMetrics?

    init() {
        super.init(frame: .zero)
        for capsule in [left, middle, right] { addSubview(capsule) }
        for (button, action) in [(back, #selector(backClicked)), (forward, #selector(forwardClicked)), (earlier, #selector(earlierClicked)),
                                 (later, #selector(laterClicked)), (month, #selector(monthClicked)), (menuButton, #selector(menuClicked)),
                                 (close, #selector(closeClicked)), (warning, #selector(warningClicked)), (read, #selector(readClicked))] {
            button.contentTintColor = Ink.text
            button.target = self
            button.action = action
        }
        warning.contentTintColor = .systemOrange
        left.content.addSubview(back)
        left.content.addSubview(forward)
        title.onClick = { [weak self] in
            guard let self else { return }
            onTitle?(middle)
        }
        for view in [earlier, title, later, month] as [NSView] { middle.content.addSubview(view) }
        faces.segmentStyle = .automatic
        faces.controlSize = .small
        faces.target = self
        faces.action = #selector(faceChosen)
        faces.setToolTip("The day as written (⌥⌘O)", forSegment: 0)
        faces.setToolTip("The day's hours (⌥⌘S)", forSegment: 1)
        linked.isBordered = false
        linked.target = self
        linked.action = #selector(linkedClicked)
        linked.image = NSImage(systemSymbolName: "arrow.turn.up.left", accessibilityDescription: "Linked from")?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .regular))
        linked.imagePosition = .imageLeading
        linked.contentTintColor = Ink.text
        linked.toolTip = "What links here"
        for view in [faces, read, linked, warning, menuButton, close] as [NSView] { right.content.addSubview(view) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func show(title text: String, detail when: String?, icon: String? = nil, metrics: OutlineMetrics) {
        self.metrics = metrics
        title.show(title: text, detail: when, icon: icon, metrics: metrics)
        styleLinked()
        needsLayout = true
    }

    private func styleLinked() {
        guard let metrics else { return }
        let typography = metrics.typography
        linked.attributedTitle = NSAttributedString(string: linked.title, attributes: [
            .font: Typography.font(typography.bodyFamily, face: typography.bodyFace, size: 13), .foregroundColor: Ink.text,
        ])
    }

    @objc private func backClicked() { onBack?() }
    @objc private func forwardClicked() { onForward?() }
    @objc private func earlierClicked() { onStep?(-1) }
    @objc private func laterClicked() { onStep?(1) }
    @objc private func monthClicked() { onMonth?(month) }
    @objc private func menuClicked() { onMenu?(menuButton) }
    @objc private func closeClicked() { onClose?() }
    @objc private func linkedClicked() { onLinked?() }
    @objc private func warningClicked() { onStatus?(warning) }
    @objc private func readClicked() { onRead?() }
    @objc private func faceChosen() { onFace?(faces.selectedSegment == 1 ? .schedule : .outline) }

    /// Out of the way, read down into the page; back, read up.
    func setTucked(_ tucked: Bool) {
        guard tucked != isTucked else { return }
        isTucked = tucked
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.2
            for capsule in [left, middle, right] { capsule.animator().alphaValue = tucked ? 0 : 1 }
        }
    }

    override func layout() {
        super.layout()
        let side = Self.capsule
        let y = ((Self.height - side) / 2).rounded()
        // At the left: back, and forward when there is a way forward.
        var x: CGFloat = 4
        back.frame = NSRect(x: x, y: 4, width: 28, height: side - 8)
        x = back.frame.maxX
        forward.isHidden = !canGoForward
        if canGoForward {
            forward.frame = NSRect(x: x, y: 4, width: 28, height: side - 8)
            x = forward.frame.maxX
        }
        left.frame = NSRect(x: max(12, leading), y: y, width: x + 4, height: side)
        // At the right, from the edge in: ×, ⋯, the warning, what links here, the page to read, the faces.
        var widths: [(NSView, CGFloat)] = []
        if !faces.isHidden { faces.sizeToFit() }
        faces.isHidden = face == nil
        if !faces.isHidden { widths.append((faces, faces.frame.width + 6)) }
        read.isHidden = !canRead
        if canRead { widths.append((read, 28)) }
        linked.isHidden = (linkedCount ?? 0) == 0
        if !linked.isHidden {
            linked.sizeToFit()
            widths.append((linked, linked.frame.width + 8))
        }
        warning.isHidden = status == nil
        if !warning.isHidden { widths.append((warning, 28)) }
        widths.append((menuButton, 28))
        close.isHidden = !closable
        if closable { widths.append((close, 26)) }
        var rx: CGFloat = 4
        for (view, width) in widths {
            let height = view === faces ? faces.frame.height : side - 8
            view.frame = NSRect(x: rx + (view === faces ? 2 : 0), y: ((side - height) / 2).rounded(), width: width - (view === faces ? 6 : 0), height: height)
            rx += width
        }
        right.frame = NSRect(x: bounds.width - 12 - (rx + 4), y: y, width: rx + 4, height: side)
        // In the middle — of the pane, as far as the others leave room — what is shown.
        let room = right.frame.minX - 10 - (left.frame.maxX + 10)
        let arrows: CGFloat = isDay ? 22 : 0
        let want = title.fittingWidth + 28 + 2 * arrows + (isDay ? 22 : 0)
        let width = max(0, min(want, room, 460))
        middle.isHidden = width < 90
        var mx = min(max(left.frame.maxX + 10, ((bounds.width - width) / 2).rounded()), right.frame.minX - 10 - width)
        mx = max(mx, left.frame.maxX + 10)
        middle.frame = NSRect(x: mx, y: y, width: width, height: side)
        earlier.isHidden = !isDay
        later.isHidden = !isDay
        month.isHidden = !isDay
        var tx: CGFloat = 8
        if isDay {
            earlier.frame = NSRect(x: 6, y: 6, width: 20, height: side - 12)
            tx = earlier.frame.maxX + 2
        }
        let trail: CGFloat = isDay ? 6 + 20 + 2 + 20 : 8
        title.frame = NSRect(x: tx, y: 0, width: max(0, width - tx - trail), height: side)
        if isDay {
            later.frame = NSRect(x: title.frame.maxX + 2, y: 6, width: 20, height: side - 12)
            month.frame = NSRect(x: later.frame.maxX + 2, y: 6, width: 20, height: side - 12)
        }
    }

    /// Only the capsules are its own, to the pointer — none, tucked away.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isTucked else { return nil }
        let local = convert(point, from: superview)
        guard [left, middle, right].contains(where: { !$0.isHidden && $0.frame.contains(local) }) else { return nil }
        return super.hitTest(point)
    }
}

/// A capsule of glass, what it holds over it.
final class GlassCapsule: NSView {
    private let glass = NSGlassEffectView()
    let content = FlippedView()
    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    init() {
        super.init(frame: .zero)
        addSubview(glass)
        addSubview(content)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        glass.frame = bounds
        glass.cornerRadius = bounds.height / 2
        content.frame = bounds
    }
}

/// What a pane shows, named in its middle capsule: the name, and — a day's
/// date, a note's age — after it. Clicked: the way to go anywhere.
final class TitleLabel: NSView {
    var onClick: (() -> Void)?
    private var name = NSAttributedString()
    private var detail = NSAttributedString()

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    func show(title: String, detail when: String?, icon: String? = nil, metrics: OutlineMetrics) {
        let typography = metrics.typography
        let font = typography.headingFont(size: 14, weight: .bold)
        let shown = NSMutableAttributedString()
        // Its own icon before its name, quieter, on its capitals.
        if let icon, let image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .medium).applying(.init(paletteColors: [Ink.secondary]))) {
            let mark = NSTextAttachment()
            mark.image = image
            mark.bounds = NSRect(x: 0, y: ((font.capHeight - image.size.height) / 2).rounded(), width: image.size.width, height: image.size.height)
            shown.append(NSAttributedString(attachment: mark))
            shown.append(NSAttributedString(string: "  "))
            shown.addAttribute(.font, value: font, range: NSRange(location: 0, length: shown.length))
        }
        shown.append(NSAttributedString(string: title, attributes: [.font: font, .foregroundColor: Ink.text]))
        name = shown
        detail = NSAttributedString(string: when.map { "  " + $0 } ?? "", attributes: [
            .font: Typography.font(typography.bodyFamily, face: typography.bodyFace, size: 12.5), .foregroundColor: Ink.secondary,
        ])
        toolTip = "Go to… (⌘K)"
        needsDisplay = true
    }

    var fittingWidth: CGFloat { ceil(name.size().width + detail.size().width) }

    override func draw(_ dirtyRect: NSRect) {
        let right = bounds.width
        let whole = NSMutableAttributedString(attributedString: name)
        whole.append(detail)
        let height = whole.size().height
        let width = min(ceil(whole.size().width), right - 8)
        let x = max(0, ((right - width) / 2).rounded())
        // The capitals in the middle, as the arrows beside are — not the
        // line's box, which has room under it for descenders.
        var top = ((bounds.height - height) / 2).rounded()
        if let font = name.attribute(.font, at: 0, effectiveRange: nil) as? NSFont, name.length > 0 {
            // Where the line puts its baseline, as laid out: under its top.
            let storage = NSTextStorage(attributedString: whole)
            let layout = NSLayoutManager()
            let container = NSTextContainer(size: NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude))
            container.lineFragmentPadding = 0
            layout.addTextContainer(container)
            storage.addLayoutManager(layout)
            let baseline = layout.location(forGlyphAt: 0).y
            top = (bounds.height / 2 + font.capHeight / 2 - baseline).rounded()
        }
        whole.draw(with: NSRect(x: x, y: top, width: width, height: height),
                   options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
    // To VoiceOver: the note's name, a button that goes anywhere.
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityLabel() -> String? { (name.string + detail.string).trimmingCharacters(in: .whitespaces) }
    override func accessibilityHelp() -> String? { "Go to… (⌘K)" }
    override func accessibilityPerformPress() -> Bool {
        onClick?()
        return true
    }

    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard bounds.contains(point) else { return }
        onClick?()
    }
}

/// The page fading out under the floating controls, once anything has
/// gone up under them: so they read over it.
final class EdgeFade: NSView {
    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        NSGradient(colors: [Ink.paper, Ink.paper.withAlphaComponent(0.85), Ink.paper.withAlphaComponent(0)],
                   atLocations: [0, 0.55, 1], colorSpace: .sRGB)?.draw(in: bounds, angle: 90)
    }
}

/// A hairline, in the rule's ink.
final class RuleView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        Ink.rule.setFill()
        bounds.fill()
    }
}
