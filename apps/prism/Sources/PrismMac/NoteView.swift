import AppKit
import Prism
import PrismEditor
import PrismKit
import SwiftUI

/// The engine's editor on a note's draft — the whole note, or a place in
/// it — set as the type is: what a note's view and a card of what links
/// to it each hold, and lay out themselves.
final class EditorHost: NSView {
    let draft: Draft
    var metrics: OutlineMetrics { didSet { model.theme = Self.theme(metrics) } }
    /// Grown or shrunk as it is written in.
    var onHeightChange: (() -> Void)?
    /// A link followed: `beside`, in the other pane.
    var onFollow: ((EditorLink, _ beside: Bool) -> Void)?
    /// The keyboard come in, or gone.
    var onFocus: ((Bool) -> Void)?
    /// Whether a link to a page leads anywhere yet.
    var pageExists: (String) -> Bool = { _ in true }
    /// What a link's page is called, where the link does not say.
    var linkLabel: (String) -> String? = { _ in nil }
    /// The pages offered for a link being typed.
    var offers: (BodyCompletion) -> [EditorOffer] = { _ in [] }
    /// Whether the keyboard is in it.
    private(set) var isFocused = false

    private let model: Model
    private var hosting: NSHostingView<Shown>!

    override var isFlipped: Bool { true }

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
        weak var owner: EditorHost?

        var body: some View {
            NoteEditorView(
                editor: model.editor, theme: model.theme, isWriting: model.isWriting, height: $model.height, refresh: model.refresh,
                pageExists: { owner?.pageExists($0) ?? true },
                linkLabel: { owner?.linkLabel($0) },
                offers: { owner?.offers($0) ?? [] },
                onChange: { owner?.draft.changed() },
                onFocus: { owner?.focused($0) },
                onFollow: { owner?.follow($0) })
        }
    }

    init(draft: Draft, metrics: OutlineMetrics) {
        self.draft = draft
        self.metrics = metrics
        model = Model(editor: draft.editor, theme: Self.theme(metrics))
        super.init(frame: .zero)
        hosting = NSHostingView(rootView: Shown(model: model, owner: self))
        hosting.sizingOptions = []
        addSubview(hosting)
        withObservationTracking({ _ = model.height }, onChange: { [weak self] in self?.heightChanged() })
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// The editor as the type is set.
    static func theme(_ metrics: OutlineMetrics) -> EditorTheme {
        let typography = metrics.typography
        var theme = EditorTheme(text: Ink.text, secondary: Ink.secondary, faint: Ink.faint, accent: Ink.accent,
                                codeBackground: NSColor.quaternaryLabelColor.withAlphaComponent(0.15),
                                highlight: Ink.marked, size: metrics.fontSize, face: .sans)
        theme.background = Ink.paper
        // As the old outline set its rows: a list's dots, links underlined in the text's ink, code on a tint.
        theme.marks = .dots
        theme.inkedLinks = typography.flat
        theme.inkedTicks = typography.flat
        theme.tintedCode = true
        theme.indent = typography.indent
        theme.rowSpacing = typography.rowSpacing
        theme.headingScale = typography.headingScale
        theme.codeScale = 0.88
        // The line's height as the old one's: its multiple of the text face's own.
        let body = metrics.body
        theme.lineHeight = metrics.lineHeightMultiple * (body.ascender - body.descender + body.leading) / metrics.fontSize
        theme.fonts = { role, size, weight, italic in
            var font: NSFont
            switch role {
            case .mono:
                font = Typography.font(typography.monospaceFamily, face: typography.monospaceFace, size: size, monospaced: true)
            case .display:
                font = typography.headingFont(size: size, weight: weight)
            case .text, .label:
                font = Typography.font(typography.bodyFamily, face: typography.bodyFace, size: size)
                if weight >= .semibold {
                    font = typography.bolder(font) ?? NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask)
                }
            }
            if italic { font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) }
            return font
        }
        return theme
    }

    /// How tall its rows are, laid out: never less than a row.
    var height: CGFloat { max(model.height, metrics.fontSize * 1.4) }

    /// How far under its top the editor's text begins: the old outline's had no such room.
    static let inset: CGFloat = 2

    private func heightChanged() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            withObservationTracking({ _ = self.model.height }, onChange: { [weak self] in self?.heightChanged() })
            onHeightChange?()
        }
    }

    /// The draft read again: shown anew.
    func reload() {
        model.editor = draft.editor
        model.refresh += 1
    }

    private func focused(_ focused: Bool) {
        isFocused = focused
        if !focused { draft.saveNow() }
        onFocus?(focused)
    }

    private func follow(_ link: EditorLink) {
        onFollow?(link, NSEvent.modifierFlags.contains(.command) || NSEvent.modifierFlags.contains(.option))
    }

    /// The keyboard in it.
    func focus() {
        model.isWriting = true
        DispatchQueue.main.async { [weak self] in self?.model.isWriting = false }
    }

    func save() { draft.saveNow() }

    override func layout() {
        super.layout()
        hosting.frame = bounds
    }
}

/// A note in a pane's column, written in where it is: its title, as the
/// old outline's first heading, and the engine's editor under it in the
/// middle of the column, as wide as the type wants its lines — the view
/// the old outline's day view was.
final class NoteView: NSView, ColumnBlock {
    let ref: NoteRef
    let editor: EditorHost
    var draft: Draft { editor.draft }
    var metrics: OutlineMetrics { didSet { editor.metrics = metrics; showTitle(); onHeightChange?(self) } }
    /// Grown or shrunk as it is written in.
    var onHeightChange: ((NoteView) -> Void)?
    private let titleField = NSTextField(labelWithString: "")

    override var isFlipped: Bool { true }

    init(ref: NoteRef, draft: Draft, metrics: OutlineMetrics) {
        self.ref = ref
        self.metrics = metrics
        editor = EditorHost(draft: draft, metrics: metrics)
        super.init(frame: .zero)
        addSubview(editor)
        titleField.lineBreakMode = .byWordWrapping
        titleField.maximumNumberOfLines = 0
        addSubview(titleField)
        showTitle()
        draft.onReload = { [weak self] in self?.reload() }
        editor.onHeightChange = { [weak self] in
            guard let self else { return }
            needsLayout = true
            onHeightChange?(self)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// The note's title, as the old outline's first row showed it: its first heading.
    private static func titleText(_ title: String, metrics: OutlineMetrics) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineHeightMultiple = metrics.lineHeightMultiple
        return NSAttributedString(string: title, attributes: [.font: metrics.heading(1), .foregroundColor: Ink.text, .paragraphStyle: paragraph])
    }

    /// The note read again: shown anew.
    func reload() {
        editor.reload()
        showTitle()
    }

    private func showTitle() {
        let title = draft.editor.heading() ?? ""
        titleField.attributedStringValue = Self.titleText(title, metrics: metrics)
        titleField.isHidden = title.isEmpty
        needsLayout = true
    }

    /// The room the title takes above the note's rows, and the rows' own spacing after it.
    private func titleHeight(width: CGFloat) -> CGFloat {
        guard !titleField.isHidden else { return 0 }
        // Laid out as the old outline laid its first row: each line the heading's own height, times the text's multiple.
        let storage = NSTextStorage(attributedString: titleField.attributedStringValue)
        let manager = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: width - metrics.indent, height: 10_000))
        container.lineFragmentPadding = 0
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
        manager.ensureLayout(for: container)
        return ceil(manager.usedRect(for: container).height) + metrics.rowSpacing
    }

    /// The keyboard in the note.
    func focus() { editor.focus() }

    func save() { editor.save() }

    // MARK: Layout

    private var column: NSRect {
        let width = min(metrics.columnWidth, bounds.width - 48)
        return NSRect(x: ((bounds.width - width) / 2).rounded(), y: 0, width: width, height: bounds.height)
    }

    private var top: CGFloat { round(metrics.fontSize * 1.6) }
    private var bottomPadding: CGFloat { round(metrics.fontSize * 1.6) }

    func desiredHeight(width: CGFloat) -> CGFloat {
        let column = min(metrics.columnWidth, width - 48)
        return top + titleHeight(width: column) + editor.height + bottomPadding
    }

    override func layout() {
        super.layout()
        let column = column
        let title = titleHeight(width: column.width)
        // A label's text stands 2 points in from its edge: drawn where the rows' words begin.
        titleField.frame = NSRect(x: column.minX + metrics.indent - 2, y: top, width: column.width - metrics.indent, height: max(title - metrics.rowSpacing, 0))
        editor.frame = NSRect(x: column.minX, y: top + title - EditorHost.inset, width: column.width, height: editor.height)
    }
}
