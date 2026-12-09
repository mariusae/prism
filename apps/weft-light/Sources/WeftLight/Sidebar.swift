import AppKit
import LightKit
import Prism

/// The sidebar: back and forward, the search pill, Today, the rivers, and
/// one line on how the notes are kept. It is the list of rivers: no tabs.
@MainActor
final class Sidebar: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    private let graph: Graph
    var onGo: ((Place) -> Void)?
    var onBack: (() -> Void)?
    var onForward: (() -> Void)?
    var onSearch: (() -> Void)?

    var canGoBack = false { didSet { backButton.isEnabled = canGoBack } }
    var canGoForward = false { didSet { forwardButton.isEnabled = canGoForward } }

    private enum Row {
        case place(Place, title: String, symbol: String, count: Int?)
        case heading(String)
    }
    private var rows: [Row] = []
    private var shown: Place = .today

    private let table = NSTableView()
    private let backButton = NSButton()
    private let forwardButton = NSButton()
    private let searchPill = NSButton()
    private let syncLabel = NSTextField(labelWithString: "")

    init(graph: Graph) {
        self.graph = graph
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let view = NSView()
        for (button, symbol, action) in [(backButton, "chevron.left", #selector(back)), (forwardButton, "chevron.right", #selector(forward))] {
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 13, weight: .medium))
            button.isBordered = false
            button.bezelStyle = .accessoryBarAction
            button.target = self
            button.action = action
            button.isEnabled = false
            button.contentTintColor = Look.secondary
            button.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(button)
        }

        searchPill.title = "Search"
        searchPill.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)
        searchPill.imagePosition = .imageLeading
        searchPill.alignment = .left
        searchPill.bezelStyle = .push
        searchPill.controlSize = .large
        searchPill.font = Look.chrome
        searchPill.contentTintColor = Look.secondary
        searchPill.target = self
        searchPill.action = #selector(search)
        searchPill.translatesAutoresizingMaskIntoConstraints = false
        let key = NSTextField(labelWithString: "⌘K")
        key.font = Look.small
        key.textColor = Look.faint
        key.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(searchPill)
        view.addSubview(key)

        let column = NSTableColumn(identifier: .init("row"))
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .sourceList
        table.rowSizeStyle = .default
        table.backgroundColor = .clear
        table.intercellSpacing = NSSize(width: 0, height: 2)
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(clicked)
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)

        syncLabel.font = Look.small
        syncLabel.textColor = Look.faint
        syncLabel.translatesAutoresizingMaskIntoConstraints = false
        syncLabel.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(syncClicked)))
        syncLabel.toolTip = "Backup"
        view.addSubview(syncLabel)

        NSLayoutConstraint.activate([
            backButton.topAnchor.constraint(equalTo: view.topAnchor, constant: 12),
            backButton.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 84),
            forwardButton.centerYAnchor.constraint(equalTo: backButton.centerYAnchor),
            forwardButton.leadingAnchor.constraint(equalTo: backButton.trailingAnchor, constant: 6),
            searchPill.topAnchor.constraint(equalTo: view.topAnchor, constant: 44),
            searchPill.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            searchPill.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            key.centerYAnchor.constraint(equalTo: searchPill.centerYAnchor),
            key.trailingAnchor.constraint(equalTo: searchPill.trailingAnchor, constant: -12),
            scroll.topAnchor.constraint(equalTo: searchPill.bottomAnchor, constant: 12),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: syncLabel.topAnchor, constant: -8),
            syncLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            syncLabel.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -12),
            syncLabel.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -14),
        ])
        self.view = view
        reload()
        showSync(graph.engine.status())
    }

    /// The rivers as the graph has them now.
    func reload() {
        let shelf = graph.shelf()
        var rows: [Row] = [.place(.today, title: "Today", symbol: "sun.max", count: nil)]
        // Inbox and Pinned are rivers like any other: they only come first.
        let first = ["Inbox", "Pinned"]
        for name in first {
            if let entry = shelf.first(where: { $0.name == name }) { rows.append(row(entry)) }
        }
        let others = shelf.filter { !first.contains($0.name) }
        if !others.isEmpty {
            rows.append(.heading("Rivers"))
            rows += others.map(row)
        }
        self.rows = rows
        table.reloadData()
        select(shown)
    }

    private func row(_ entry: RiverEntry) -> Row {
        let symbol = entry.icon.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) == nil ? nil : $0 }
            ?? (entry.name == "Inbox" ? "tray" : entry.name == "Pinned" ? "pin" : entry.isQuery ? "line.3.horizontal.decrease" : "square.stack")
        return .place(.river(entry.name), title: entry.name, symbol: symbol, count: entry.count > 0 ? Int(entry.count) : nil)
    }

    func select(_ place: Place) {
        shown = place
        let index = rows.firstIndex { if case .place(let p, _, _, _) = $0 { p == place } else { false } }
        if let index { table.selectRowIndexes([index], byExtendingSelection: false) } else { table.deselectAll(nil) }
    }

    func showSync(_ status: SyncStatus) {
        syncLabel.stringValue = switch status {
        case .idle where graph.engine.remoteUrl() == nil: "On this Mac"
        case .idle: Account.shared.isSignedIn ? "Backed up" : "Sign in to back up"
        case .syncing: "Backing up…"
        case .synced: "Backed up"
        case .failed(let message, _, let needsSignIn): needsSignIn ? "Sign in to back up" : "Not backed up: \(message)"
        }
    }

    /// Asked about backup: where its menu is to be shown.
    var onSyncClicked: ((NSView) -> Void)?
    @objc private func syncClicked() { onSyncClicked?(syncLabel) }

    @objc private func back() { onBack?() }
    @objc private func forward() { onForward?() }
    @objc private func search() { onSearch?() }

    @objc private func clicked() {
        guard table.clickedRow >= 0, case .place(let place, _, _, _) = rows[table.clickedRow] else { return }
        onGo?(place)
    }

    // MARK: The table

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    // MARK: Rivers put in order, by dragging

    private static let riverType = NSPasteboard.PasteboardType("com.mariusae.weft-light.river")

    /// The rows that can be put in order: the rivers under the heading.
    private var orderable: Range<Int>? {
        guard let heading = rows.firstIndex(where: { if case .heading = $0 { true } else { false } }) else { return nil }
        return (heading + 1)..<rows.count
    }

    private func riverName(at row: Int) -> String? {
        guard rows.indices.contains(row), case .place(.river(let name), _, _, _) = rows[row] else { return nil }
        return name
    }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> (any NSPasteboardWriting)? {
        guard orderable?.contains(row) == true, let name = riverName(at: row) else { return nil }
        let item = NSPasteboardItem()
        item.setString(name, forType: Self.riverType)
        return item
    }

    func tableView(_ tableView: NSTableView, validateDrop info: any NSDraggingInfo, proposedRow row: Int, proposedDropOperation operation: NSTableView.DropOperation) -> NSDragOperation {
        guard info.draggingSource as? NSTableView === table, let orderable else { return [] }
        // Between rows only, and only among the rivers that can be put in order.
        if operation == .on { tableView.setDropRow(row, dropOperation: .above) }
        return row >= orderable.lowerBound && row <= orderable.upperBound ? .move : []
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: any NSDraggingInfo, row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
        guard let orderable, let name = info.draggingPasteboard.string(forType: Self.riverType) else { return false }
        var names = orderable.compactMap(riverName(at:))
        guard let from = names.firstIndex(of: name) else { return false }
        let to = row - orderable.lowerBound
        names.remove(at: from)
        names.insert(name, at: from < to ? to - 1 : to)
        graph.order(rivers: names)
        reload()
        return true
    }

    /// The rivers as the sidebar lists them: what ⌘1–9 go to.
    var riverNames: [String] { rows.indices.compactMap(riverName(at:)) }

    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
        if case .heading = rows[row] { return true }
        return false
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        if case .heading = rows[row] { return false }
        return true
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        switch rows[row] {
        case .heading(let title):
            let label = NSTextField(labelWithString: title)
            label.font = .systemFont(ofSize: 11, weight: .semibold)
            label.textColor = Look.faint
            return label
        case .place(_, let title, let symbol, let count):
            let cell = NSTableCellView()
            let image = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage())
            image.contentTintColor = Look.secondary
            let label = NSTextField(labelWithString: title)
            label.font = Look.chrome
            label.lineBreakMode = .byTruncatingTail
            let number = NSTextField(labelWithString: count.map(String.init) ?? "")
            number.font = Look.small
            number.textColor = Look.faint
            for view in [image, label, number] as [NSView] {
                view.translatesAutoresizingMaskIntoConstraints = false
                cell.addSubview(view)
            }
            cell.textField = label
            cell.imageView = image
            NSLayoutConstraint.activate([
                image.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
                image.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                image.widthAnchor.constraint(equalToConstant: 16),
                label.leadingAnchor.constraint(equalTo: image.trailingAnchor, constant: 7),
                label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                number.leadingAnchor.constraint(greaterThanOrEqualTo: label.trailingAnchor, constant: 6),
                number.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -6),
                number.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            return cell
        }
    }
}
