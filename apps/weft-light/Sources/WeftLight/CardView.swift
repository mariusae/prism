import AppKit
import LightKit
import Prism
import PrismEditor
import SwiftUI

/// A note in a river: its title, its words — PrismEditor's editor, written
/// in where it is — and at its foot what links to it, folded to one line.
/// No box: a hairline under it parts it from the next.
@MainActor
final class CardView: FlippedView, NSTextFieldDelegate {
    let path: String
    private let graph: Graph
    private let draft: Draft
    private let model: Model
    private var host: NSHostingView<Shown>!
    private let titleField = NSTextField(labelWithString: "")
    private let footButton = NSButton()
    private let footList = NSStackView()
    private var linked: [LinkedFrom] = []
    private var footOpen = false
    private let date: Date?

    var onHeightChange: (() -> Void)?
    /// Folded, or opened again.
    var onFold: ((Bool) -> Void)?
    /// Let go of, from the river it is in.
    var onClose: (() -> Void)?
    /// What its menu offers: made when it is asked for.
    var menuProvider: (() -> NSMenu?)?
    /// Shows its title only.
    var isFolded = false { didSet { if isFolded != oldValue { foldChanged() } } }
    /// Whether it can be let go of here: it is in a saved river.
    var canClose = false { didSet { closeButton.isHidden = !canClose || !isHovered; grip.isHidden = closeButton.isHidden } }
    /// What a card is dragged by, to put it elsewhere in its river.
    private lazy var grip = Grip(card: self)
    private let foldButton = NSButton()
    private let closeButton = NSButton()
    private var isHovered = false
    var onOpen: ((String) -> Void)?
    var onFollow: ((EditorLink) -> Void)?
    var isLast = false { didSet { if isLast != oldValue { needsDisplay = true } } }

    /// What the SwiftUI editor is given, kept where it can be changed.
    @MainActor @Observable
    final class Model {
        var editor: NoteEditor
        var theme: EditorTheme
        var height: CGFloat = 0
        var isWriting = false
        var refresh = 0
        init(editor: NoteEditor, theme: EditorTheme) {
            self.editor = editor
            self.theme = theme
        }
    }

    struct Shown: View {
        @Bindable var model: Model
        weak var owner: CardView?

        var body: some View {
            NoteEditorView(
                editor: model.editor, theme: model.theme, isWriting: model.isWriting, height: $model.height, refresh: model.refresh,
                pageExists: { owner?.pageExists($0) ?? true },
                linkLabel: { owner?.linkLabel($0) },
                offers: { owner?.offers($0) ?? [] },
                onChange: { owner?.changed() },
                onFocus: { owner?.focused($0) },
                onFollow: { owner?.onFollow?($0) })
            // At the top of its room, never centred in it: room the words don't
            // fill yet — a picture still loading, a height not yet measured — is left below them.
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }

    init(graph: Graph, path: String) {
        self.graph = graph
        self.path = path
        draft = graph.draft(path)
        date = Days.date(of: path)
        model = Model(editor: draft.editor, theme: Look.theme)
        super.init(frame: .zero)
        host = NSHostingView(rootView: Shown(model: model, owner: self))
        host.sizingOptions = []
        addSubview(host)

        titleField.font = Look.titleFont
        titleField.textColor = Look.text
        titleField.lineBreakMode = .byWordWrapping
        titleField.maximumNumberOfLines = 0
        titleField.cell?.wraps = true
        titleField.delegate = self
        // A note's title is written where it is; a day's is its date.
        if date == nil {
            titleField.isEditable = true
            titleField.focusRingType = .none
            titleField.placeholderString = "Untitled"
        }
        addSubview(titleField)

        footButton.isBordered = false
        footButton.font = Look.small
        footButton.contentTintColor = Look.secondary
        footButton.alignment = .left
        footButton.target = self
        footButton.action = #selector(toggleFoot)
        footButton.isHidden = true
        addSubview(footButton)
        footList.orientation = .vertical
        footList.alignment = .leading
        footList.spacing = 6
        footList.isHidden = true
        addSubview(footList)

        for (button, symbol, action) in [(foldButton, "chevron.down", #selector(toggleFold)), (closeButton, "xmark", #selector(close))] {
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 11, weight: .semibold))
            button.isBordered = false
            button.contentTintColor = Look.faint
            button.target = self
            button.action = action
            button.isHidden = true
            addSubview(button)
        }
        grip.isHidden = true
        addSubview(grip)
        foldButton.toolTip = "Fold"
        closeButton.toolTip = "Take out of this river"

        showTitle()
        draft.onReload = { [weak self] in self?.reload() }
        observeHeight()
        // What links here comes a moment after the card is up: never in the way of its first frame.
        DispatchQueue.main.async { [weak self] in self?.refreshFoot() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    // MARK: The note

    private func observeHeight() {
        withObservationTracking({ _ = model.height }, onChange: { [weak self] in
            DispatchQueue.main.async {
                guard let self else { return }
                self.observeHeight()
                self.needsLayout = true
                self.onHeightChange?()
            }
        })
    }

    private func reload() {
        model.editor = draft.editor
        model.refresh += 1
        showTitle()
    }

    private func showTitle() {
        if let date {
            let title = NSMutableAttributedString(string: Days.title(of: date), attributes: [.font: Look.titleFont, .foregroundColor: Look.text])
            if let near = Days.nearName(of: date) {
                // Today is told by its colour, as it heads the day it is.
                if near == "Today" { title.addAttribute(.foregroundColor, value: Look.accent, range: NSRange(location: 0, length: title.length)) }
                title.append(NSAttributedString(string: "  " + near, attributes: [.font: Look.small, .foregroundColor: Look.faint]))
            }
            titleField.attributedStringValue = title
        } else {
            let title = draft.editor.title() ?? ""
            // A note with no title shows none: its words begin the card. Folded, it is named by them.
            isUntitled = title.isEmpty && !titleField.isFirstResponderEditing
            titleField.stringValue = isUntitled && isFolded ? (graph.page(path)?.label ?? "") : title
            titleField.isHidden = isUntitled && !isFolded
            titleField.textColor = isUntitled ? Look.secondary : Look.text
        }
        needsLayout = true
    }

    /// A note with no title: shown without one.
    private var isUntitled = false

    func controlTextDidEndEditing(_ notification: Notification) {
        let title = titleField.stringValue.trimmingCharacters(in: .whitespaces)
        guard date == nil, title != (draft.editor.title() ?? "") else { return }
        draft.editor.setTitle(title: title)
        draft.changed()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        // Return in the title goes on into the words.
        if selector == #selector(NSResponder.insertNewline(_:)) {
            window?.makeFirstResponder(nil)
            focus()
            return true
        }
        return false
    }

    private func changed() { draft.changed() }

    private func focused(_ focused: Bool) {
        if !focused { draft.saveNow() }
    }

    private func pageExists(_ name: String) -> Bool { graph.resolve(name)?.exists ?? false }

    private func linkLabel(_ name: String) -> String? {
        guard let path = graph.resolve(name)?.path, let page = graph.page(path), page.isUntitled else { return nil }
        return page.label
    }

    private func offers(_ completion: BodyCompletion) -> [EditorOffer] {
        graph.find(completion.typed, limit: 8).map { page in
            EditorOffer(name: page.title, title: page.label, symbol: page.kind == "day" ? "calendar" : "doc.text")
        }
    }

    /// The keyboard in the note's words.
    func focus() {
        model.isWriting = true
        DispatchQueue.main.async { [weak self] in self?.model.isWriting = false }
    }

    // MARK: Folded, closed, its menu

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { setHovered(true) }
    override func mouseExited(with event: NSEvent) { setHovered(false) }

    private func setHovered(_ hovered: Bool) {
        isHovered = hovered
        foldButton.isHidden = !hovered && !isFolded
        closeButton.isHidden = !hovered || !canClose
        grip.isHidden = closeButton.isHidden
    }

    @objc private func toggleFold() {
        isFolded.toggle()
        onFold?(isFolded)
    }

    @objc private func close() { onClose?() }

    private func foldChanged() {
        foldButton.image = NSImage(systemSymbolName: isFolded ? "chevron.right" : "chevron.down", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .semibold))
        foldButton.toolTip = isFolded ? "Open" : "Fold"
        host.isHidden = isFolded
        // Folded, its title is what opens it again: not written in.
        titleField.isEditable = !isFolded && date == nil
        showTitle()
        footButton.isHidden = isFolded || linked.isEmpty
        footList.isHidden = isFolded || !footOpen
        foldButton.isHidden = !isHovered && !isFolded
        needsLayout = true
        onHeightChange?()
    }

    override func menu(for event: NSEvent) -> NSMenu? { menuProvider?() }

    /// A click on a folded card's title opens it.
    override func mouseDown(with event: NSEvent) {
        if isFolded, event.clickCount == 1 {
            toggleFold()
            return
        }
        super.mouseDown(with: event)
    }

    // MARK: What links here

    /// Asks again what links here: one question, whatever it finds.
    func refreshFoot() {
        let now = graph.linkedFrom(path)
        guard now != linked else { return }
        linked = now
        let names = linked.prefix(2).map { Self.name(of: $0.page) }
        let more = linked.count - names.count
        footButton.title = linked.isEmpty ? "" : "Linked from " + names.joined(separator: ", ") + (more > 0 ? " and \(more) more" : "")
        footButton.isHidden = linked.isEmpty || isFolded
        if footOpen { fillFootList() }
        needsLayout = true
        onHeightChange?()
    }

    /// What a page is called at a card's foot: a day as its title says it.
    private static func name(of page: PageInfo) -> String {
        Days.date(of: page.path).map { Days.title(of: $0) } ?? page.label
    }

    @objc private func toggleFoot() {
        footOpen.toggle()
        if footOpen { fillFootList() }
        footList.isHidden = !footOpen
        needsLayout = true
        onHeightChange?()
    }

    private func fillFootList() {
        footList.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for from in linked.prefix(30) {
            let context = from.links.first.map { inlinePlainText(text: $0.context).trimmingCharacters(in: .whitespaces) } ?? ""
            let line = NSMutableAttributedString(string: Self.name(of: from.page), attributes: [.font: NSFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: Look.text])
            if !context.isEmpty {
                line.append(NSAttributedString(string: "  " + context, attributes: [.font: Look.small, .foregroundColor: Look.secondary]))
            }
            let button = NSButton(title: "", target: self, action: #selector(openLinked(_:)))
            button.attributedTitle = line
            button.isBordered = false
            button.alignment = .left
            button.lineBreakMode = .byTruncatingTail
            button.identifier = NSUserInterfaceItemIdentifier(from.page.path)
            button.translatesAutoresizingMaskIntoConstraints = false
            footList.addArrangedSubview(button)
            button.widthAnchor.constraint(lessThanOrEqualTo: footList.widthAnchor).isActive = true
        }
    }

    @objc private func openLinked(_ sender: NSButton) {
        if let path = sender.identifier?.rawValue { onOpen?(path) }
    }

    // MARK: Layout

    private func titleHeight(width: CGFloat) -> CGFloat {
        if isUntitled, !isFolded { return 0 }
        guard !titleField.stringValue.isEmpty || date == nil else { return 0 }
        return ceil(titleField.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: 10_000)).height ?? 24)
    }

    private var editorHeight: CGFloat { isFolded ? 0 : max(model.height, (Look.textSize * 1.5).rounded()) }
    private var footHeight: CGFloat { footButton.isHidden ? 0 : 18 + 10 }
    private var footListHeight: CGFloat { footOpen && !isFolded ? footList.fittingSize.height + 8 : 0 }

    func desiredHeight(width: CGFloat) -> CGFloat {
        if isFolded { return (Look.cardPad * 0.6).rounded() * 2 + titleHeight(width: width - Look.theme.step) }
        let title = titleHeight(width: width - Look.theme.step)
        return Look.cardPad + (title > 0 ? title + 8 : 0) + editorHeight + footHeight + footListHeight + Look.cardPad
    }

    override func layout() {
        super.layout()
        let width = bounds.width
        let step = Look.theme.step
        var y = isFolded ? (Look.cardPad * 0.6).rounded() : Look.cardPad
        let title = titleHeight(width: width - step)
        // The title stands where the words begin: past the step their marks are drawn in.
        titleField.frame = NSRect(x: step - 2, y: y, width: width - step - 24, height: title)
        let line = title > 0 ? min(title, ceil(Look.titleFont.ascender - Look.titleFont.descender)) : (Look.textSize * 1.5).rounded()
        let lineMiddle = y + line / 2
        foldButton.frame = NSRect(x: (step - 20) / 2 - 2, y: lineMiddle - 10, width: 20, height: 20)
        closeButton.frame = NSRect(x: width - 20, y: lineMiddle - 10, width: 20, height: 20)
        grip.frame = NSRect(x: width - 46, y: lineMiddle - 10, width: 20, height: 20)
        y += title > 0 ? title + 8 : 0
        if isFolded { return }
        host.frame = NSRect(x: 0, y: y, width: width, height: editorHeight)
        y += editorHeight
        if !footButton.isHidden {
            y += 10
            footButton.frame = NSRect(x: step, y: y, width: width - step, height: 18)
            y += 18
        }
        if footOpen {
            y += 8
            footList.frame = NSRect(x: step + 8, y: y, width: width - step - 8, height: footList.fittingSize.height)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !isLast else { return }
        Look.rule.setFill()
        NSRect(x: Look.theme.step, y: bounds.maxY - 1, width: bounds.width - Look.theme.step, height: 1).fill()
    }
}

/// The type a card is dragged as: its page's path.
extension NSPasteboard.PasteboardType {
    static let card = NSPasteboard.PasteboardType("com.mariusae.weft-light.card")
}

/// A card's grip: dragged, it carries the card to elsewhere in its river.
final class Grip: NSView, NSDraggingSource {
    private weak var card: CardView?

    init(card: CardView) {
        self.card = card
        super.init(frame: .zero)
        let image = NSImageView(image: NSImage(systemSymbolName: "line.3.horizontal", accessibilityDescription: "Move")!)
        image.symbolConfiguration = .init(pointSize: 11, weight: .semibold)
        image.contentTintColor = Look.faint
        image.frame = NSRect(x: 0, y: 0, width: 20, height: 20)
        image.autoresizingMask = [.width, .height]
        addSubview(image)
        toolTip = "Drag to move"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
    override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) && !isHidden ? self : nil }
    override func mouseDown(with event: NSEvent) {}

    override func mouseDragged(with event: NSEvent) {
        guard let card else { return }
        let item = NSPasteboardItem()
        item.setString(card.path, forType: .card)
        let dragged = NSDraggingItem(pasteboardWriter: item)
        // The card's top, as it looks, under the pointer.
        let shown = NSRect(x: 0, y: 0, width: card.bounds.width, height: min(card.bounds.height, 120))
        let picture = card.bitmapImageRepForCachingDisplay(in: shown).map { rep -> NSImage in
            card.cacheDisplay(in: shown, to: rep)
            let image = NSImage(size: shown.size)
            image.addRepresentation(rep)
            return image
        }
        // Held by the grip where it is on the card: near its right end, at its top.
        let at = convert(event.locationInWindow, from: nil)
        let fromRight = card.bounds.width - frame.midX
        dragged.setDraggingFrame(NSRect(x: at.x - (shown.width - fromRight), y: at.y - shown.height + 20, width: shown.width, height: shown.height), contents: picture)
        beginDraggingSession(with: [dragged], event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? .move : []
    }
}

private extension NSTextField {
    /// Whether it is being written in now.
    var isFirstResponderEditing: Bool { currentEditor() != nil }
}
