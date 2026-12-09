import AppKit
import LightKit
import Prism
import PrismEditor

/// The river's scroll view, which says when it is scrolled by hand.
final class RiverScrollView: NSScrollView {
    var onScrolledByHand: (() -> Void)?
    override func scrollWheel(with event: NSEvent) {
        onScrolledByHand?()
        super.scrollWheel(with: event)
    }
}

/// The river's cards stand on it; a card dragged over it is told to the river.
final class RiverDocument: FlippedView {
    enum Phase { case entered, updated, exited, dropped }
    var dragged: ((NSDraggingInfo?, Phase) -> NSDragOperation)?

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { dragged?(sender, .entered) ?? [] }
    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation { dragged?(sender, .updated) ?? [] }
    override func draggingExited(_ sender: (any NSDraggingInfo)?) { _ = dragged?(sender, .exited) }
    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool { dragged?(sender, .dropped) == .move }
}

/// A menu item that runs a closure.
final class MenuAction: NSMenuItem {
    private let run: () -> Void
    init(title: String, action: @escaping () -> Void) {
        run = action
        super.init(title: title, action: #selector(runAction), keyEquivalent: "")
        target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError() }

    @objc private func runAction() { run() }
}

/// A river: its cards one under another down a column, flat, a hairline
/// between them. Only the cards near what is seen are made — each with its
/// editor — and those far from it let go, their room kept by the height
/// each was last seen at.
@MainActor
final class RiverController: NSViewController {
    private let graph: Graph
    private(set) var place: Place = .today
    /// The pages it shows, in order.
    private(set) var paths: [String] = []
    /// How tall each card was, last it was laid out: the room kept for it while it isn't made.
    private var heights: [String: CGFloat] = [:]
    private var cards: [String: CardView] = [:]
    private let scrollView = RiverScrollView()
    /// Whether the window stays on today while the days above it are laid
    /// out: until it is scrolled by hand.
    private var holdsToday = false
    private let document = RiverDocument()
    /// Where a card dragged would be put: a line between cards.
    private let dropLine = NSView()
    /// The cards held by hand in the river shown, while one is dragged.
    private var heldWhileDragging: Set<String> = []
    private let empty = NSTextField(labelWithString: "")

    var onOpen: ((String) -> Void)?
    /// Asked to show a place: a card's menu's Open as River.
    var onGo: ((Place) -> Void)?
    /// The cards folded here: in a saved river, as the river keeps them; elsewhere, while the app is open.
    private var folded: Set<String> = []
    private var foldedElsewhere: [Place: Set<String>] = [:]
    var onFollow: ((EditorLink) -> Void)?
    /// Told once a pass has laid out cards: what launch is measured to.
    var onLaidOut: (() -> Void)?

    /// Room above the first card: the titlebar's.
    private static let top: CGFloat = 40
    /// A card not yet measured: about a title and a few lines.
    private static let estimate: CGFloat = 150

    init(graph: Graph) {
        self.graph = graph
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let view = NSView()
        view.wantsLayer = true
        scrollView.documentView = document
        document.registerForDraggedTypes([.card])
        document.dragged = { [weak self] info, phase in self?.dragged(info, phase) ?? [] }
        dropLine.wantsLayer = true
        dropLine.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
        dropLine.layer?.cornerRadius = 1
        dropLine.isHidden = true
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = true
        scrollView.backgroundColor = Look.paper
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentView.postsBoundsChangedNotifications = true
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.onScrolledByHand = { [weak self] in self?.holdsToday = false }
        view.addSubview(scrollView)
        empty.font = Look.chrome
        empty.textColor = Look.faint
        empty.alignment = .center
        empty.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(empty)
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            empty.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            empty.centerYAnchor.constraint(equalTo: view.centerYAnchor),
        ])
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.frameDidChangeNotification, object: scrollView)
        self.view = view
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        layoutCards()
    }

    // MARK: What it shows

    /// How far down it is scrolled.
    var scroll: Double { Double(scrollView.contentView.bounds.minY) }

    func show(_ place: Place, scroll: Double) {
        holdsToday = false
        if place != self.place {
            for card in cards.values { letGo(card) }
            cards.removeAll()
        }
        self.place = place
        paths = paths(of: place)
        if case .river(let name) = place { folded = graph.folded(inRiver: name) } else { folded = foldedElsewhere[place] ?? [] }
        empty.stringValue = paths.isEmpty ? (place == .today ? "" : "Nothing in this river yet") : ""
        layoutCards()
        // Today, come to anew: its card at the top, the past above it to scroll back to.
        if place == .today, scroll == 0 {
            scrollToToday()
            return
        }
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: scroll))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        layoutCards()
    }

    /// Today's card at the top of the window. Cards above it are laid out
    /// as they come into view; the window stays on today while they do.
    func scrollToToday() {
        guard place == .today else { return }
        holdsToday = true
        for _ in 0..<3 {
            layoutCards()
            guard let frame = frame(of: Days.today) else { return }
            scrollView.contentView.scroll(to: NSPoint(x: 0, y: max(frame.minY - Self.top, 0)))
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }
        layoutCards()
    }

    /// Where a page's card is, made or not.
    private func frame(of path: String) -> NSRect? {
        if let card = cards[path] { return card.frame }
        var y = Self.top
        for each in paths {
            let height = heights[each] ?? Self.estimate
            if each == path { return NSRect(x: 0, y: y, width: 0, height: height) }
            y += height
        }
        return nil
    }

    private func paths(of place: Place) -> [String] {
        switch place {
        case .today: graph.days()
        case .river(let name): graph.pages(ofRiver: name)
        case .note(let path): [path]
        case .linksTo(let path): [path] + graph.linkedFrom(path).map(\.page.path)
        }
    }

    /// Shown again from what the graph says now: pages come and go; the cards made stay.
    func reload() {
        let now = paths(of: place)
        if now != paths {
            for (path, card) in cards where !now.contains(path) {
                letGo(card)
                cards.removeValue(forKey: path)
            }
            paths = now
        }
        cards.values.forEach { $0.refreshFoot() }
        layoutCards()
    }

    /// Pages the index changed: the river read again when it is made of what the index finds.
    func pagesChanged(_ changed: Set<String>) {
        switch place {
        case .today: reload()
        case .river(let name):
            folded = graph.folded(inRiver: name)
            for (path, card) in cards { card.isFolded = folded.contains(path) }
            reload()
        case .note, .linksTo: cards.values.forEach { $0.refreshFoot() }
        }
    }

    func scrollToTop() {
        if place == .today { return scrollToToday() }
        scrollView.contentView.scroll(to: .zero)
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    /// The keyboard in the first card — in the days, today's.
    func focusFirst() {
        layoutCards()
        guard let first = place == .today ? Days.today : paths.first, let card = cards[first] else { return }
        card.focus()
    }

    // MARK: Laying out

    private var laying = false

    @objc private func scrolled() { layoutCards() }

    /// Places every card, making those near what is seen and letting go of those far from it.
    func layoutCards() {
        guard !laying, isViewLoaded else { return }
        laying = true
        defer { laying = false }
        let width = scrollView.contentSize.width
        let column = min(Look.measure, width - 2 * Look.gutter)
        let x = ((width - column) / 2).rounded()
        let visible = scrollView.contentView.bounds
        let near = visible.insetBy(dx: 0, dy: -visible.height * 1.5)
        let keep = visible.insetBy(dx: 0, dy: -visible.height * 4)

        // What is at the top of the window stays there while cards above it change height:
        // today, while the days are come to anew; else the first card seen.
        let today = holdsToday ? frame(of: Days.today).map { (Days.today, visible.minY - $0.minY) } : nil
        let anchor = today ?? paths.lazy.compactMap { path -> (String, CGFloat)? in
            guard let card = self.cards[path], card.frame.maxY > visible.minY else { return nil }
            return (path, visible.minY - card.frame.minY)
        }.first

        var y = Self.top
        var frames: [String: NSRect] = [:]
        for path in paths {
            var height = heights[path] ?? Self.estimate
            let frame = NSRect(x: x, y: y, width: column, height: height)
            if frame.intersects(near) || cards[path] != nil && frame.intersects(keep) {
                let card = cards[path] ?? make(path)
                height = card.desiredHeight(width: column)
                heights[path] = height
            }
            frames[path] = NSRect(x: x, y: y, width: column, height: height)
            y += height
        }
        for (path, card) in cards {
            guard let frame = frames[path], frame.intersects(keep) else {
                letGo(card)
                cards.removeValue(forKey: path)
                continue
            }
            if card.frame != frame { card.frame = frame }
            card.isLast = path == paths.last
        }
        // Room under the last card: in the days, enough for today to stand at the top with room to write under it.
        let room = place == .today ? max(240, scrollView.contentSize.height * 0.7) : 240
        let height = max(y + room, scrollView.contentSize.height)
        if document.frame.size != NSSize(width: width, height: height) {
            document.frame = NSRect(x: 0, y: 0, width: width, height: height)
        }
        if let (path, offset) = anchor, visible.minY > 0 || today != nil, let frame = frames[path], abs(frame.minY + offset - visible.minY) > 0.5 {
            scrollView.contentView.scroll(to: NSPoint(x: 0, y: frame.minY + offset))
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }
        if !cards.isEmpty { onLaidOut?() }
    }

    private func make(_ path: String) -> CardView {
        let card = CardView(graph: graph, path: path)
        card.onHeightChange = { [weak self] in self?.setNeedsLayout() }
        card.onOpen = { [weak self] path in self?.onOpen?(path) }
        card.onFollow = { [weak self] link in self?.onFollow?(link) }
        card.isFolded = folded.contains(path)
        if case .river = place { card.canClose = true }
        card.onFold = { [weak self] isFolded in self?.fold(path, isFolded) }
        card.onClose = { [weak self] in self?.close(path) }
        card.menuProvider = { [weak self] in self?.menu(for: path) }
        document.addSubview(card)
        cards[path] = card
        return card
    }

    private func fold(_ path: String, _ isFolded: Bool) {
        if isFolded { folded.insert(path) } else { folded.remove(path) }
        if case .river(let name) = place { graph.setFolded(isFolded, path, inRiver: name) } else { foldedElsewhere[place] = folded }
    }

    /// Takes a card out of the saved river shown: one held let go, one found hidden.
    func close(_ path: String) {
        guard case .river(let name) = place else { return }
        graph.remove(path, fromRiver: name)
        reload()
    }

    /// Holds a page in the saved river shown, at its end; nothing elsewhere.
    func add(_ path: String) -> Bool {
        guard case .river(let name) = place else { return false }
        graph.add(path, toRiver: name)
        reload()
        if let card = cards[path] { scrollView.contentView.scrollToVisible(card.frame) }
        return true
    }

    // MARK: Cards put in order, by dragging

    /// Where a card dropped at a point would go: before which card (`nil`:
    /// after the last held), and the line that shows it.
    private func drop(at point: NSPoint, river name: String) -> (before: String?, y: CGFloat) {
        var before: String?
        for path in paths {
            guard let frame = frame(of: path), point.y < frame.midY else { continue }
            before = path
            break
        }
        // Among what the query finds is no order to put a card in: after the last held.
        if let target = before, !heldWhileDragging.contains(target) { before = nil }
        let y: CGFloat
        if let before, let frame = frame(of: before) {
            y = frame.minY
        } else if let last = paths.last(where: { heldWhileDragging.contains($0) }), let frame = frame(of: last) {
            y = frame.maxY
        } else {
            y = Self.top
        }
        return (before, y)
    }

    private func dragged(_ info: NSDraggingInfo?, _ phase: RiverDocument.Phase) -> NSDragOperation {
        guard case .river(let name) = place, let info, let path = info.draggingPasteboard.string(forType: .card), paths.contains(path) else {
            dropLine.isHidden = true
            return []
        }
        if phase == .entered { heldWhileDragging = Set(paths.filter { graph.holds(name, $0) }) }
        let point = document.convert(info.draggingLocation, from: nil)
        let (before, y) = drop(at: point, river: name)
        switch phase {
        case .entered, .updated:
            let column = cards.values.first?.frame ?? document.bounds
            if dropLine.superview == nil { document.addSubview(dropLine) }
            dropLine.frame = NSRect(x: column.minX, y: y - 1, width: column.width, height: 2)
            dropLine.isHidden = false
            return .move
        case .exited:
            dropLine.isHidden = true
            return []
        case .dropped:
            dropLine.isHidden = true
            graph.move(path, inRiver: name, before: before)
            reload()
            return .move
        }
    }

    // MARK: A card's menu

    private func menu(for path: String) -> NSMenu {
        let menu = NSMenu()
        func item(_ title: String, _ action: @escaping () -> Void) -> NSMenuItem {
            let item = MenuAction(title: title, action: action)
            menu.addItem(item)
            return item
        }
        if place != .note(path) { _ = item("Open") { [weak self] in self?.onOpen?(path) } }
        _ = item("Open as River") { [weak self] in self?.onGo?(.linksTo(path)) }
        let rivers = NSMenuItem(title: "Add to River", action: nil, keyEquivalent: "")
        let list = NSMenu()
        for entry in graph.shelf() where !entry.isQuery || entry.name == "Inbox" || entry.name == "Pinned" {
            let name = entry.name
            let add = MenuAction(title: name) { [weak self] in self?.graph.add(path, toRiver: name) }
            add.state = graph.holds(name, path) ? .on : .off
            list.addItem(add)
        }
        if !list.items.isEmpty { list.addItem(.separator()) }
        list.addItem(MenuAction(title: "New River…") { [weak self] in self?.onNewRiver?(path) })
        rivers.submenu = list
        menu.addItem(rivers)
        if case .river(let name) = place { _ = item("Take Out of “\(name)”") { [weak self] in self?.close(path) } }
        menu.addItem(.separator())
        let isFolded = folded.contains(path)
        _ = item(isFolded ? "Open Card" : "Fold Card") { [weak self] in
            self?.cards[path]?.isFolded = !isFolded
            self?.fold(path, !isFolded)
        }
        let archived = graph.isMarked(path, "archived")
        _ = item(archived ? "Unarchive" : "Archive") { [weak self] in self?.graph.mark(path, "archived", !archived) }
        let isPrivate = graph.isMarked(path, "private")
        _ = item(isPrivate ? "Not Private" : "Private") { [weak self] in self?.graph.mark(path, "private", !isPrivate) }
        menu.addItem(.separator())
        _ = item("Copy Link") { [weak self] in
            guard let self else { return }
            let name = graph.page(path)?.title ?? graph.label(of: path)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString("[[\(name)]]", forType: .string)
        }
        _ = item("Show in Finder") { [weak self] in
            guard let self else { return }
            NSWorkspace.shared.activateFileViewerSelecting([graph.root.appendingPathComponent(path)])
        }
        return menu
    }

    /// Asked to make a river, with a page in it.
    var onNewRiver: ((String?) -> Void)?

    private func letGo(_ card: CardView) {
        card.removeFromSuperview()
        graph.release(card.path)
    }

    private var pending = false

    /// Lays the cards out again, once, after what changed has settled.
    private func setNeedsLayout() {
        guard !pending else { return }
        pending = true
        DispatchQueue.main.async { [weak self] in
            self?.pending = false
            self?.layoutCards()
        }
    }

    /// The cards made now, by path: for what is measured.
    var madeCards: [String: CardView] { cards }
}
