import AppKit
import LightKit
import Prism

/// The one box (⌘K): notes and rivers by name, commands after `>`, and a
/// new note of what was typed when nothing has that name. What is chosen
/// is shown beside the list before it is opened.
@MainActor
final class Palette: NSObject, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate {
    enum Choice {
        case page(String)
        case river(String)
        case create(String)
        case today, toggleSidebar, syncNow, reveal
        /// A page held in the river shown (⌘↩).
        case add(String)
        /// A new saved river of a name, with a page in it, perhaps.
        case makeRiver(String, with: String?)
        case newRiver
    }

    /// What the box is for: finding, or naming something new.
    enum Mode {
        case find
        case newNote
        /// A new river's name, and the page to put in it.
        case newRiver(with: String?)
    }

    private struct Item {
        var title: String
        var detail: String
        var symbol: String
        var choice: Choice
        /// The path of the page it opens, for its preview.
        var path: String?
    }

    var onChoose: ((Choice) -> Void)?

    private let graph: Graph
    private weak var parent: NSWindow?
    private let mode: Mode
    private let panel: NSPanel
    private let field = NSTextField()
    private let table = NSTableView()
    private let preview = NSTextView()
    private var items: [Item] = []

    private static let size = NSSize(width: 720, height: 420)

    init(graph: Graph, over parent: NSWindow, mode: Mode) {
        self.graph = graph
        self.parent = parent
        self.mode = mode
        panel = KeyPanel(contentRect: NSRect(origin: .zero, size: Self.size), styleMask: [.borderless], backing: .buffered, defer: true)
        super.init()
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.delegate = self

        let back = NSVisualEffectView()
        back.material = .popover
        back.state = .active
        back.wantsLayer = true
        back.layer?.cornerRadius = 12
        back.layer?.masksToBounds = true
        panel.contentView = back

        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 18)
        field.placeholderString = switch mode {
        case .find: "Search notes and rivers, or > for commands"
        case .newNote: "New note’s title"
        case .newRiver: "New river’s name"
        }
        field.delegate = self
        let rule = NSBox()
        rule.boxType = .separator

        let column = NSTableColumn(identifier: .init("item"))
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .plain
        table.rowHeight = 30
        table.backgroundColor = .clear
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(chooseSelected)
        let list = NSScrollView()
        list.documentView = table
        list.drawsBackground = false
        list.hasVerticalScroller = true
        list.autohidesScrollers = true

        preview.isEditable = false
        preview.isSelectable = false
        preview.drawsBackground = false
        preview.textContainerInset = NSSize(width: 14, height: 12)
        let previewScroll = NSScrollView()
        previewScroll.documentView = preview
        previewScroll.drawsBackground = false
        previewScroll.hasVerticalScroller = false
        preview.autoresizingMask = [.width]
        let divider = NSBox()
        divider.boxType = .separator

        for view in [field, rule, list, divider, previewScroll] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            back.addSubview(view)
        }
        NSLayoutConstraint.activate([
            field.topAnchor.constraint(equalTo: back.topAnchor, constant: 16),
            field.leadingAnchor.constraint(equalTo: back.leadingAnchor, constant: 18),
            field.trailingAnchor.constraint(equalTo: back.trailingAnchor, constant: -18),
            rule.topAnchor.constraint(equalTo: field.bottomAnchor, constant: 12),
            rule.leadingAnchor.constraint(equalTo: back.leadingAnchor),
            rule.trailingAnchor.constraint(equalTo: back.trailingAnchor),
            list.topAnchor.constraint(equalTo: rule.bottomAnchor, constant: 6),
            list.leadingAnchor.constraint(equalTo: back.leadingAnchor, constant: 6),
            list.bottomAnchor.constraint(equalTo: back.bottomAnchor, constant: -6),
            list.widthAnchor.constraint(equalTo: back.widthAnchor, multiplier: 0.46),
            divider.topAnchor.constraint(equalTo: rule.bottomAnchor),
            divider.bottomAnchor.constraint(equalTo: back.bottomAnchor),
            divider.leadingAnchor.constraint(equalTo: list.trailingAnchor, constant: 6),
            divider.widthAnchor.constraint(equalToConstant: 1),
            previewScroll.topAnchor.constraint(equalTo: rule.bottomAnchor),
            previewScroll.leadingAnchor.constraint(equalTo: divider.trailingAnchor),
            previewScroll.trailingAnchor.constraint(equalTo: back.trailingAnchor),
            previewScroll.bottomAnchor.constraint(equalTo: back.bottomAnchor),
        ])
    }

    func show(typed: String) {
        guard let parent else { return }
        let frame = parent.frame
        panel.setFrameOrigin(NSPoint(x: frame.midX - Self.size.width / 2, y: frame.maxY - 110 - Self.size.height))
        field.stringValue = typed
        update()
        parent.addChildWindow(panel, ordered: .above)
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(field)
        field.currentEditor()?.selectedRange = NSRange(location: (typed as NSString).length, length: 0)
    }

    func close() {
        parent?.removeChildWindow(panel)
        panel.orderOut(nil)
    }

    func windowDidResignKey(_ notification: Notification) { close() }

    // MARK: Finding

    func controlTextDidChange(_ notification: Notification) { update() }

    private func update() {
        let typed = field.stringValue
        items = switch mode {
        case .find: find(typed)
        case .newNote: createItems(typed)
        case .newRiver(let page): riverItems(typed, with: page)
        }
        table.reloadData()
        if !items.isEmpty { table.selectRowIndexes([0], byExtendingSelection: false) }
        showPreview()
    }

    private func createItems(_ typed: String) -> [Item] {
        let title = typed.trimmingCharacters(in: .whitespaces)
        return [Item(title: title.isEmpty ? "Untitled" : title, detail: "New note", symbol: "square.and.pencil", choice: .create(title.isEmpty ? "Untitled" : title))]
    }

    private func riverItems(_ typed: String, with page: String?) -> [Item] {
        let name = typed.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return [] }
        let taken = graph.shelf().contains { $0.name.caseInsensitiveCompare(name) == .orderedSame }
        return [Item(title: name, detail: taken ? "A river has this name" : "New river", symbol: "square.stack", choice: taken ? .river(name) : .makeRiver(name, with: page))]
    }

    private func find(_ typed: String) -> [Item] {
        let trimmed = typed.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix(">") { return commands(String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces)) }
        var items: [Item] = []
        let shelf = graph.shelf()
        let rivers = trimmed.isEmpty ? shelf : shelf.filter { $0.name.localizedCaseInsensitiveContains(trimmed) }
        items += rivers.prefix(trimmed.isEmpty ? 4 : 6).map {
            Item(title: $0.name, detail: $0.count == 1 ? "River, 1 note" : "River, \($0.count) notes", symbol: "square.stack", choice: .river($0.name))
        }
        items += graph.find(trimmed, limit: 20).map { page in
            Item(title: page.kind == "day" ? (Days.date(of: page.path).map { Days.title(of: $0) } ?? page.label) : page.label,
                 detail: page.kind == "day" ? "Day" : "", symbol: page.kind == "day" ? "calendar" : "doc.text",
                 choice: .page(page.path), path: page.path)
        }
        // A name nothing has: a note of it.
        if !trimmed.isEmpty, !items.contains(where: { $0.title.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            items.append(Item(title: trimmed, detail: "New note", symbol: "square.and.pencil", choice: .create(trimmed)))
        }
        return items
    }

    private func commands(_ typed: String) -> [Item] {
        let all: [Item] = [
            Item(title: "Go to Today", detail: "⌘D", symbol: "sun.max", choice: .today),
            Item(title: "Toggle Sidebar", detail: "⌘\\", symbol: "sidebar.left", choice: .toggleSidebar),
            Item(title: "New River…", detail: "", symbol: "square.stack", choice: .newRiver),
            Item(title: "Back Up Now", detail: "", symbol: "arrow.triangle.2.circlepath", choice: .syncNow),
            Item(title: "Show in Finder", detail: "", symbol: "folder", choice: .reveal),
        ]
        return typed.isEmpty ? all : all.filter { $0.title.localizedCaseInsensitiveContains(typed) }
    }

    /// What is chosen, as its words begin: the note's first lines, or a river's notes.
    private func showPreview() {
        let row = table.selectedRow
        var text = ""
        if row >= 0, row < items.count {
            let item = items[row]
            if let path = item.path, let file = graph.read(path) {
                text = Self.plain(file)
            } else if case .river(let name) = item.choice {
                text = graph.pages(ofRiver: name).prefix(20).map { "· " + graph.label(of: $0) }.joined(separator: "\n")
            }
        }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 3
        preview.textStorage?.setAttributedString(NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 12.5), .foregroundColor: Look.secondary, .paragraphStyle: paragraph]))
    }

    /// A note's words without its Markdown: past its frontmatter, its first lines.
    static func plain(_ file: String) -> String {
        var lines = file.components(separatedBy: "\n")[...]
        if lines.first == "---", let end = lines.dropFirst().firstIndex(of: "---") { lines = lines[(end + 1)...] }
        return lines.prefix(40).map { line in
            let depth = line.prefix { $0 == " " || $0 == "\t" }.count / 2
            let words = line.replacingOccurrences(of: #"^\s*(#{1,6}\s+|[-*+]\s+(\[.\]\s+)?|\d+[.)]\s+|>\s?)"#, with: "", options: .regularExpression)
            return String(repeating: "   ", count: depth) + inlinePlainText(text: words)
        }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Keys

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveDown(_:)): move(1)
        case #selector(NSResponder.moveUp(_:)): move(-1)
        case #selector(NSResponder.insertNewline(_:)): chooseSelected()
        case #selector(NSResponder.cancelOperation(_:)): close()
        default: return false
        }
        return true
    }

    private func move(_ by: Int) {
        guard !items.isEmpty else { return }
        let row = max(0, min(items.count - 1, table.selectedRow + by))
        table.selectRowIndexes([row], byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    @objc private func chooseSelected() {
        let row = table.selectedRow
        guard row >= 0, row < items.count else { return }
        var choice = items[row].choice
        // ⌘↩: a page held in the river shown, rather than opened.
        if NSApp.currentEvent?.modifierFlags.contains(.command) == true, case .page(let path) = choice { choice = .add(path) }
        close()
        onChoose?(choice)
    }

    // MARK: The list

    func numberOfRows(in tableView: NSTableView) -> Int { items.count }

    func tableViewSelectionDidChange(_ notification: Notification) { showPreview() }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let item = items[row]
        let cell = NSTableCellView()
        let image = NSImageView(image: NSImage(systemSymbolName: item.symbol, accessibilityDescription: nil) ?? NSImage())
        image.contentTintColor = Look.secondary
        let title = NSTextField(labelWithString: item.title)
        title.font = .systemFont(ofSize: 13.5)
        title.lineBreakMode = .byTruncatingTail
        let detail = NSTextField(labelWithString: item.detail)
        detail.font = Look.small
        detail.textColor = Look.faint
        for view in [image, title, detail] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(view)
        }
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        NSLayoutConstraint.activate([
            image.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 8),
            image.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            image.widthAnchor.constraint(equalToConstant: 16),
            title.leadingAnchor.constraint(equalTo: image.trailingAnchor, constant: 8),
            title.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            detail.leadingAnchor.constraint(greaterThanOrEqualTo: title.trailingAnchor, constant: 8),
            detail.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -8),
            detail.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }
}

/// A borderless panel that can take the keyboard.
private final class KeyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}
