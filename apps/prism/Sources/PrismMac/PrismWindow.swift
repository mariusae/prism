import AppKit
import Prism
import PrismKit

/// A window on the graph: the list the lens chosen gathers, on glass at its
/// left, the lenses along its top — or, put away, on a capsule at the foot —
/// and the note, the whole height, its controls floating over its top — or
/// two side by side, the second opened with ⌘ held. As many windows as
/// wanted, each its own.
final class PrismWindow: NSWindowController, NSWindowDelegate, NSMenuItemValidation {
    /// What a window was left showing, to show again.
    struct State: Codable {
        var lens: Lens = .daily
        var listShown = true
        var panes: [PaneHistory] = [PaneHistory(PanePlace(.day(.today)))]
        var active = 0
        var frame: String?
        var query: String?
    }

    let session: Session
    private let root = WindowRoot()
    private let lenses = LensSwitcher()
    /// ⌘K: go to a note or a day, or find words, over the page.
    private let commandBar = Finder()
    /// By the window's buttons: the list out, or put away.
    private let sidebarButton = CloseButton(symbol: "sidebar.left", pointSize: 14, toolTip: "Show or Hide the List (⌥⌘L)")
    /// Under it, the list put away: glass, as the panes' controls have.
    private let sidebarGlass = GlassCapsule()
    /// Behind the list: glass, inset from the window's edges.
    private let listGlass = NSGlassEffectView()
    private let list = LensList()
    private var panes: [NotePane] = []
    private var activeIndex = 0
    private(set) var lens: Lens = .daily
    private var listShown = true
    private var responderWatch: NSKeyValueObservation?
    /// A mouse's back and forward buttons, over this window.
    private var mouseButtons: Any?
    private var searchQuery = ""

    private var activePane: NotePane { panes[min(activeIndex, panes.count - 1)] }

    init(session: Session, state: State?) {
        self.session = session
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 780),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.backgroundColor = Ink.paper
        window.minSize = NSSize(width: 560, height: 360)
        window.tabbingMode = .disallowed
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        window.contentView = root
        root.layoutHandler = { [weak self] in self?.layoutWindow() }
        root.addSubview(listGlass)
        root.addSubview(list)
        root.addSubview(lenses)
        root.addSubview(sidebarGlass)
        root.addSubview(sidebarButton)
        sidebarButton.contentTintColor = Ink.text
        sidebarButton.target = self
        sidebarButton.action = #selector(toggleList(_:))

        let state = state ?? State()
        lens = state.lens == .search ? .daily : state.lens
        listShown = state.listShown
        searchQuery = state.query ?? ""
        list.query = searchQuery
        for history in state.panes.prefix(2) {
            let pane = makePane(history.current)
            pane.restore(history)
        }
        if panes.isEmpty { _ = makePane(PanePlace(.day(.today))) }
        activeIndex = min(max(0, state.active), panes.count - 1)
        if let frame = state.frame {
            window.setFrame(NSRectFromString(frame), display: false)
        } else if let front = session.frontWindow?.window, front !== window {
            window.setFrame(front.frame.offsetBy(dx: 28, dy: -28), display: false)
        } else {
            window.center()
        }

        lenses.onLens = { [weak self] lens in self?.choose(lens) }
        list.face = session.face
        list.typography = session.face.typography()
        list.onChoose = { [weak self] item, beside in self?.choose(item, beside: beside) }
        list.onCheck = { [weak self] item in self?.check(item) }
        list.onSearch = { [weak self] query in
            self?.searchQuery = query
            self?.refreshList()
            self?.session.writeWindows()
        }
        list.onEnter = { [weak self] in self?.activePane.focusNote() }
        commandBar.placeholder = Self.goToPrompt
        commandBar.hintText = Self.goToHint
        commandBar.search = { [weak self] query in self?.session.find(query) ?? [] }
        commandBar.onChoose = { [weak self] place, beside in
            guard let self else { return }
            let choice = commandChoice
            closeCommandBar()
            if let choice { return choice(place) }
            open(place.path, beside: beside)
        }
        commandBar.onClose = { [weak self] in self?.closeCommandBar() }

        mouseButtons = NSEvent.addLocalMonitorForEvents(matching: .otherMouseDown) { [weak self] event in
            guard let self, event.window === self.window, [3, 4].contains(event.buttonNumber) else { return event }
            self.mouseStep(event.buttonNumber == 3 ? -1 : 1, at: event.locationInWindow)
            return nil
        }
        responderWatch = window.observe(\.firstResponder) { [weak self] window, _ in
            MainActor.assumeIsolated {
                guard let self, let view = window.firstResponder as? NSView else { return }
                guard let index = self.panes.firstIndex(where: { view.isDescendant(of: $0) }) else { return }
                self.activate(index)
            }
        }
        lenses.lens = lens
        lenses.inboxCount = session.notes(in: .inbox).count
        showStatus()
        updatePanes()
        refreshList()
        layoutWindow()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    var state: State {
        State(lens: lens, listShown: listShown, panes: panes.map(\.history), active: activeIndex,
              frame: window.map { NSStringFromRect($0.frame) }, query: searchQuery.isEmpty ? nil : searchQuery)
    }

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        activePane.focusNote()
    }

    func windowWillClose(_ notification: Notification) {
        if let mouseButtons { NSEvent.removeMonitor(mouseButtons) }
        mouseButtons = nil
        session.windowClosed(self)
    }

    func windowDidResize(_ notification: Notification) { placeWindowButtons() }
    func windowDidMove(_ notification: Notification) { session.writeWindows() }
    func windowDidEndLiveResize(_ notification: Notification) { session.writeWindows() }

    // MARK: Panes

    private func makePane(_ place: PanePlace) -> NotePane {
        let pane = NotePane(session: session, place: place)
        pane.onActivate = { [weak self] pane in
            guard let self, let index = panes.firstIndex(where: { $0 === pane }) else { return }
            activate(index)
        }
        pane.onMoved = { [weak self] _ in
            self?.updatePanes()
            self?.refreshList()
            self?.session.writeWindows()
        }
        pane.onOpenURL = { [weak self] url, pane, beside in self?.follow(url, from: pane, beside: beside) }
        pane.onOpenPath = { [weak self] path, pane, beside in
            guard let self, let index = panes.firstIndex(where: { $0 === pane }) else { return }
            activate(index)
            open(path, beside: beside)
        }
        pane.onOpenName = { [weak self] name, pane, beside in
            guard let self, let index = panes.firstIndex(where: { $0 === pane }) else { return }
            activate(index)
            openNamed(name, beside: beside)
        }
        pane.onClose = { [weak self] pane in self?.closePane(pane) }
        pane.onGoTo = { [weak self] _, view in self?.openCommandBar("", from: view) }
        pane.onRelate = { [weak self] pane in self?.chooseRelated(for: pane) }
        pane.onStatus = { [weak self] view in self?.showStatusMenu(from: view) }
        root.addSubview(pane, positioned: .below, relativeTo: listGlass)
        panes.append(pane)
        return pane
    }

    private func activate(_ index: Int) {
        guard index != activeIndex, panes.indices.contains(index) else { return }
        activeIndex = index
        updatePanes()
        refreshList()
        showStatus()
    }

    private func updatePanes() {
        for (i, pane) in panes.enumerated() {
            pane.isActive = i == activeIndex
            pane.closable = panes.count > 1
        }
        list.selected = activePane.place.path
        window?.title = NotePane.name(of: activePane.ref, session: session).0
    }

    /// A note opened: in the pane worked in — or, `beside`, in the other,
    /// a second made for it when there is one only.
    func open(_ path: String, beside: Bool = false, fromList: Bool = false) {
        let place = PanePlace(path: path)
        if beside {
            if panes.count == 1 {
                let pane = makePane(place)
                activeIndex = panes.count - 1
                layoutWindow()
                pane.focusNote()
            } else {
                activeIndex = activeIndex == 0 ? 1 : 0
                activePane.go(place)
            }
        } else {
            activePane.go(place)
        }
        updatePanes()
        refreshList()
        session.writeWindows()
        // From the list: the keyboard stays there, to go on down it.
        if fromList { window?.makeFirstResponder(list) } else { activePane.focusNote() }
    }

    /// A link to a note by name: the note, by date, title or alias — made, when there is none of that name.
    func openNamed(_ name: String, beside: Bool) {
        if let resolved = session.notebook.resolve(name) {
            open(resolved.path, beside: beside)
        } else {
            open(session.engine.pathForTitle(title: name), beside: beside)
        }
    }

    private func closePane(_ pane: NotePane) {
        guard panes.count > 1, let index = panes.firstIndex(where: { $0 === pane }) else { return }
        pane.saveNotes()
        pane.removeFromSuperview()
        panes.remove(at: index)
        activeIndex = 0
        updatePanes()
        layoutWindow()
        activePane.focusNote()
        refreshList()
        session.writeWindows()
    }

    /// Follows a link to the web, or a file in the graph.
    private func follow(_ url: URL, from pane: NotePane, beside: Bool) {
        if let index = panes.firstIndex(where: { $0 === pane }) { activate(index) }
        switch url.scheme {
        case nil, "":
            let path = url.path.removingPercentEncoding ?? url.path
            guard path.hasPrefix("assets/"), !path.contains("..") else { return NSSound.beep() }
            NSWorkspace.shared.open(session.root.appendingPathComponent(path))
        default:
            NSWorkspace.shared.open(url)
        }
    }

    func shows(_ ref: NoteRef) -> Bool { panes.contains { $0.shows(ref) } }

    // MARK: The lens, and its list

    /// A lens chosen: its list shown — out, if it was put away.
    private func choose(_ lens: Lens, keepShown: Bool = true) {
        self.lens = lens
        listShown = true
        lenses.lens = lens
        refreshList()
        layoutWindow()
        if listShown, lens == .search { list.focusSearch() }
        session.writeWindows()
    }

    /// The list, as the lens gathers it now.
    func refreshList() {
        lenses.inboxCount = session.notes(in: .inbox).count
        guard listShown else { return }
        list.selected = activePane.place.path
        switch lens {
        case .daily:
            list.show(.daily, sections: [ListSection(title: "Days", items: recentDays())])
        case .inbox:
            list.show(.inbox, sections: [ListSection(title: nil, items: session.notes(in: .inbox).map { noteItem($0, checkable: true) })])
        case .pinned:
            list.show(.pinned, sections: [ListSection(title: nil, items: session.notes(in: .pinned).map { noteItem($0) })])
        case .tasks:
            list.show(.tasks, sections: taskSections())
        case .search:
            list.show(.search, sections: [ListSection(title: nil, items: searchItems(searchQuery))])
        }
    }

    /// What a note says first: its first rows, plain, as a line or two.
    private func snippet(_ path: String) -> String? {
        // A private note's words kept out of lists: said to be private, no more.
        if session.notebook.page(path)?.isPrivate == true { return "Private" }
        guard let file = session.notebook.read(path) else { return nil }
        // Its words, from the Markdown: past its frontmatter and its first heading, each line without the marks it opens with.
        var lines = file.components(separatedBy: "\n")[...]
        if lines.first == "---", let end = lines.dropFirst().firstIndex(of: "---") { lines = lines[(end + 1)...] }
        let marks = #"^\s*(#{1,6}\s+|>\s?|([-*+]|\d+[.)])\s+(\[.\]\s+)?)"#
        let words = lines.filter { !$0.hasPrefix("# ") }.compactMap { line -> String? in
            let plain = inlinePlainText(text: line.replacingOccurrences(of: marks, with: "", options: .regularExpression)).trimmingCharacters(in: .whitespaces)
            return plain.isEmpty ? nil : plain
        }
        let joined = words.prefix(3).joined(separator: " · ")
        return joined.isEmpty ? nil : String(joined.prefix(220))
    }

    private func noteItem(_ entry: NoteEntry, checkable: Bool = false) -> ListItem {
        ListItem(path: entry.path, title: session.name(of: entry.path).title,
                 detail: entry.day == nil ? DayNames.ago(entry.modified) : nil, snippet: snippet(entry.path), checkable: checkable)
    }

    /// The days lately written in, the newest first — today among them, written in or not.
    private func recentDays() -> [ListItem] {
        var days = Set(session.notebook.days.keys)
        days.insert(.today)
        return days.sorted(by: >).prefix(60).map { day in
            let path = GraphPaths.dailyPath(for: day)
            let detail = day == .today ? "Today" : day == Day.today.adding(-1) ? "Yesterday" : nil
            return ListItem(path: path, title: DayNames.title(day), detail: detail, snippet: snippet(path))
        }
    }

    /// The tasks still to do, by the note they are in.
    private func taskSections() -> [ListSection] {
        let tasks = session.notebook.openTasks()
        var order: [String] = []
        var byNote: [String: [TaskInfo]] = [:]
        for task in tasks {
            if byNote[task.path] == nil { order.append(task.path) }
            byNote[task.path, default: []].append(task)
        }
        return order.map { path in
            ListSection(title: session.name(of: path).title, items: (byNote[path] ?? []).map { task in
                ListItem(path: task.path, title: inlinePlainText(text: task.text), detail: nil, snippet: nil, checkable: true, task: task)
            })
        }
    }

    /// Notes named by the words first, then those with the words in them.
    private func searchItems(_ query: String) -> [ListItem] {
        let words = query.trimmingCharacters(in: .whitespaces)
        guard !words.isEmpty else { return [] }
        return session.notebook.search(words, limit: 40).map { hit in
            ListItem(path: hit.path, title: session.name(of: hit.path).title,
                     detail: session.entry(hit.path).map { DayNames.ago($0.modified) }, snippet: hit.snippet)
        }
    }

    /// A row's circle ticked: a task done; a note out of the inbox.
    private func check(_ item: ListItem) {
        if let task = item.task {
            _ = try? session.engine.setTask(path: task.path, row: task.row, text: task.text, done: true)
        } else if lens == .inbox {
            session.setFrontmatter(item.path, "inbox", nil)
        }
        refreshList()
    }

    /// A note chosen in the list.
    private func choose(_ item: ListItem, beside: Bool) {
        open(item.path, beside: beside, fromList: true)
    }

    // MARK: Keeping up

    func notesChanged(_ paths: Set<String>) {
        panes.forEach { $0.notesChanged(paths) }
        refreshList()
        updatePanes()
    }

    func typographyChanged() {
        panes.forEach { $0.typographyChanged() }
        list.face = session.face
        list.typography = session.face.typography()
        refreshList()
    }

    func saveNotes() { panes.forEach { $0.saveNotes() } }
    func showSync() { showStatus() }
    func showReview(_ paths: [String]) { showStatus() }

    /// Something to look at — the sync gone wrong, notes to review — said
    /// by a warning on the pane worked in; nothing, said by nothing.
    private func showStatus() {
        var lines: [String] = []
        if case .failed(let message, _, _) = session.syncStatus { lines.append("Sync failed: " + message) }
        if !session.toReview.isEmpty { lines.append("\(session.toReview.count) \(session.toReview.count == 1 ? "note" : "notes") to review") }
        let status = lines.isEmpty ? nil : lines.joined(separator: " · ")
        for (i, pane) in panes.enumerated() { pane.status = i == activeIndex ? status : nil }
    }

    private func showStatusMenu(from view: NSView) {
        let menu = NSMenu()
        if case .failed(let message, _, _) = session.syncStatus {
            let failed = NSMenuItem(title: "Sync failed: " + message, action: nil, keyEquivalent: "")
            failed.isEnabled = false
            menu.addItem(failed)
            menu.addItem(ClosureMenuItem(title: "Sync Now") { [weak self] in self?.session.syncNow() })
        }
        if !session.toReview.isEmpty {
            if menu.numberOfItems > 0 { menu.addItem(.separator()) }
            let head = NSMenuItem(title: "Notes to Review", action: nil, keyEquivalent: "")
            head.isEnabled = false
            menu.addItem(head)
            for path in session.toReview {
                menu.addItem(ClosureMenuItem(title: session.name(of: path).title) { [weak self] in self?.open(path) })
            }
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: view.bounds.height + 4), in: view)
    }

    // MARK: Layout

    /// Never narrower than its top row: the window's buttons, the sidebar's, the lenses.
    private var listWidth: CGFloat {
        let least = Self.buttonsEnd + 28 + 6 + LensSwitcher.width + 14 - Self.inset
        return listShown ? min(max(340, least), max(least, (window?.frame.width ?? 1000) * 0.28)) : 0
    }
    /// Between the list's glass and the window's edges.
    private static let inset: CGFloat = 8
    /// Where the window's buttons end: the sidebar's button after them, then the rest.
    private static let buttonsEnd: CGFloat = 78
    /// The middle of the window's top row: its buttons, the sidebar's, the lenses, every pane's controls.
    static let barMiddle: CGFloat = 30

    private func layoutWindow() {
        let bounds = root.bounds
        commandBar.frame = bounds
        let inset = Self.inset
        list.isHidden = !listShown
        listGlass.isHidden = !listShown
        listGlass.frame = listShown ? NSRect(x: inset, y: inset, width: listWidth, height: bounds.height - 2 * inset) : .zero
        listGlass.cornerRadius = 16
        list.frame = NSRect(x: inset, y: inset, width: listWidth, height: bounds.height - 2 * inset)
        // The lenses: along the list's top, past the window's buttons — or, it put away, floating at the foot.
        lenses.floats = !listShown
        let middle = Self.barMiddle
        sidebarGlass.isHidden = listShown
        sidebarButton.frame = NSRect(x: Self.buttonsEnd, y: middle - 14, width: 28, height: 28)
        sidebarGlass.frame = listShown ? .zero : sidebarButton.frame.insetBy(dx: -4, dy: -4)
        if listShown {
            lenses.frame = NSRect(x: sidebarButton.frame.maxX + 6, y: middle - LensSwitcher.side / 2,
                                  width: LensSwitcher.width, height: LensSwitcher.side)
        } else {
            let size = lenses.preferredSize
            lenses.frame = NSRect(x: 16, y: bounds.height - 16 - size.height, width: size.width, height: size.height)
        }
        let left = listShown ? listGlass.frame.maxX + inset / 2 : 0
        // The columns side by side, evenly: the panes.
        let columns: [NSView] = panes
        // Each its share of the width: even, till a divider is dragged.
        if shares.count != columns.count { shares = Self.savedShares(columns.count) }
        let available = bounds.width - left
        var x = left
        for (i, column) in columns.enumerated() {
            let end = i == columns.count - 1 ? bounds.width : (x + shares[i] * available).rounded()
            column.frame = NSRect(x: x.rounded(), y: 0, width: end - x.rounded(), height: bounds.height)
            x = end
        }
        placeDividers(between: columns)
        for (i, pane) in panes.enumerated() {
            pane.ruledLeft = i > 0
            // The first, with nothing at its left: clear of the window's buttons.
            pane.leading = i == 0 && !listShown ? sidebarButton.frame.maxX + 12 : 0
        }
        placeWindowButtons()
    }

    // MARK: Column widths

    /// The columns' shares of the width, left to right, summing to one.
    private var shares: [CGFloat] = []
    private var dividers: [ColumnDivider] = []
    /// The shares as a drag began: the two either side moved from them.
    private var dragStart: [CGFloat] = []
    private static let columnLeast: CGFloat = 300

    /// The widths last dragged to, for so many columns; else even.
    private static func savedShares(_ count: Int) -> [CGFloat] {
        let even = Array(repeating: 1 / CGFloat(count), count: count)
        guard let saved = UserDefaults.standard.array(forKey: "Columns.\(count)") as? [Double], saved.count == count,
              abs(saved.reduce(0, +) - 1) < 0.01 else { return even }
        return saved.map { CGFloat($0) }
    }

    /// A divider on each boundary between columns, over them, to drag.
    private func placeDividers(between columns: [NSView]) {
        while dividers.count < columns.count - 1 {
            let divider = ColumnDivider()
            let index = dividers.count
            divider.onBegin = { [weak self] in self?.dragStart = self?.shares ?? [] }
            divider.onDrag = { [weak self] dx in self?.dragDivider(index, by: dx) }
            divider.onEnd = { [weak self] in self?.saveShares() }
            divider.onReset = { [weak self] in self?.evenColumns() }
            dividers.append(divider)
        }
        while dividers.count > max(0, columns.count - 1) { dividers.removeLast().removeFromSuperview() }
        for (i, divider) in dividers.enumerated() {
            // Over the panes and the reader, under the list and the command bar.
            if divider.superview == nil || root.subviews.firstIndex(of: divider)! < root.subviews.firstIndex(of: columns[i + 1])! {
                root.addSubview(divider, positioned: .above, relativeTo: columns[i + 1])
            }
            divider.frame = NSRect(x: columns[i].frame.maxX - ColumnDivider.width / 2, y: 0, width: ColumnDivider.width, height: root.bounds.height)
        }
    }

    /// The boundary after column `index` moved: that column and the next
    /// share the width between them, each kept to its least.
    private func dragDivider(_ index: Int, by dx: CGFloat) {
        guard dragStart.count == shares.count, index + 1 < shares.count else { return }
        let available = root.bounds.width - (listShown ? listGlass.frame.maxX + Self.inset / 2 : 0)
        guard available > 0 else { return }
        let pair = dragStart[index] + dragStart[index + 1]
        let least = min(Self.columnLeast / available, pair / 2)
        let left = min(max(dragStart[index] + dx / available, least), pair - least)
        shares[index] = left
        shares[index + 1] = pair - left
        layoutWindow()
    }

    private func saveShares() {
        UserDefaults.standard.set(shares.map(Double.init), forKey: "Columns.\(shares.count)")
    }

    /// A divider double-clicked: the columns even again.
    private func evenColumns() {
        shares = Array(repeating: 1 / CGFloat(shares.count), count: shares.count)
        UserDefaults.standard.removeObject(forKey: "Columns.\(shares.count)")
        layoutWindow()
    }

    /// Close, minimise and zoom in line with the bars' middles.
    private func placeWindowButtons() {
        guard let window, !window.styleMask.contains(.fullScreen) else { return }
        let buttons = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].compactMap { window.standardWindowButton($0) }
        guard let bar = buttons.first?.superview, let container = bar.superview else { return }
        let height = PaneChrome.height
        let frame = NSRect(x: container.frame.minX, y: window.frame.height - height, width: container.frame.width, height: height)
        if container.frame != frame { container.frame = frame }
        for button in buttons {
            let y = ((height - button.frame.height) / 2).rounded()
            if button.frame.minY != y { button.setFrameOrigin(NSPoint(x: button.frame.minX, y: y)) }
        }
    }

    // MARK: Commands

    @objc func showLens(_ sender: NSMenuItem) {
        guard Lens.listed.indices.contains(sender.tag) else { return }
        choose(Lens.listed[sender.tag], keepShown: true)
    }

    /// The list out, or put away: ⌥⌘L, or the sidebar's button by the window's.
    @objc func toggleList(_ sender: Any?) {
        listShown.toggle()
        refreshList()
        layoutWindow()
        if listShown, lens == .search { list.focusSearch() }
        session.writeWindows()
    }

    /// A mouse's back or forward button: in the pane the pointer is over.
    private func mouseStep(_ by: Int, at point: NSPoint) {
        let local = root.convert(point, from: nil)
        let pane = panes.first { $0.frame.contains(local) } ?? activePane
        if let index = panes.firstIndex(where: { $0 === pane }) { activate(index) }
        if by < 0 { pane.goBack() } else { pane.goForward() }
    }

    // MARK: Go to

    @objc func showCommandBar(_ sender: Any?) { openCommandBar("") }
    func commandBarForScript(_ query: String) { openCommandBar(query) }

    /// ⌘K: dropped from the name of the pane worked in, as an address bar's.
    private func openCommandBar(_ query: String, from view: NSView? = nil) {
        session.save()
        if commandBar.superview == nil {
            commandBar.frame = root.bounds
            root.addSubview(commandBar)
        }
        root.layoutSubtreeIfNeeded()
        let source = view ?? activePane.titleAnchor
        let frame = commandBar.convert(source.bounds, from: source)
        commandBar.anchor = NSPoint(x: frame.midX, y: commandBar.isFlipped ? frame.minY : frame.maxY)
        commandBar.open(face: session.face, query: query)
    }

    private func closeCommandBar() {
        commandBar.removeFromSuperview()
        if commandChoice != nil {
            commandChoice = nil
            commandBar.placeholder = Self.goToPrompt
            commandBar.hintText = Self.goToHint
        }
        activePane.focusNote()
    }

    /// The bar asked for a place, not gone to: what is done with it.
    private var commandChoice: ((Place) -> Void)?
    private static let goToPrompt = "Go to a note or a day, or find words"
    private static let goToHint = "↩ Open   ⌘↩ Beside"

    /// Another note to relate a pane's to, asked in the bar as Go to asks.
    private func chooseRelated(for pane: NotePane) {
        commandBar.placeholder = "Relate to a note or a day"
        commandBar.hintText = "↩ Relate"
        commandChoice = { [weak pane] place in
            guard let pane, place.path != pane.ref.path else { return NSSound.beep() }
            pane.relate(to: place.path)
        }
        openCommandBar("", from: pane === activePane ? nil : pane.titleAnchor)
    }

    /// ⌃⌘L: the note in front related to another.
    @objc func relateNote(_ sender: Any?) { chooseRelated(for: activePane) }

    @objc func goBack(_ sender: Any?) { activePane.goBack() }
    @objc func goForward(_ sender: Any?) { activePane.goForward() }

    /// ⌘D: today.
    @objc func goToday(_ sender: Any?) { activePane.go(PanePlace(.day(.today))) }

    @objc func previousDay(_ sender: Any?) { activePane.stepDay(-1) }
    @objc func nextDay(_ sender: Any?) { activePane.stepDay(1) }

    @objc func findInNote(_ sender: Any?) {
        let item = NSMenuItem()
        item.tag = Int(NSFindPanelAction.showFindPanel.rawValue)
        (window?.firstResponder as? NSTextView)?.performFindPanelAction(item)
    }

    /// ⌘W: the pane worked in, beside another; else the window.
    @objc func closePaneOrWindow(_ sender: Any?) {
        if panes.count > 1 { closePane(activePane) } else { window?.performClose(sender) }
    }

    @objc func syncNow(_ sender: Any?) { session.syncNow() }

    // MARK: The note's own

    private var menuNote: NoteEntry? { session.entry(activePane.ref.path) }

    @objc func toggleInbox(_ sender: Any?) {
        guard let note = menuNote else { return NSSound.beep() }
        session.setFrontmatter(note.path, "inbox", note.isInInbox ? nil : "true")
    }

    @objc func togglePinned(_ sender: Any?) {
        guard let note = menuNote, note.day == nil else { return NSSound.beep() }
        session.setFrontmatter(note.path, "pinned", note.pin == nil ? String(session.notebook.nextPinOrder) : nil)
    }

    @objc func toggleTopic(_ sender: Any?) {
        guard let note = menuNote, note.day == nil else { return NSSound.beep() }
        session.setFrontmatter(note.path, "topic", note.isTopic ? nil : "true")
    }

    @objc func togglePrivate(_ sender: Any?) {
        guard let note = menuNote else { return NSSound.beep() }
        session.setFrontmatter(note.path, "private", note.isPrivate ? nil : "true")
    }

    @objc func copyNoteLink(_ sender: Any?) {
        guard let note = menuNote else { return NSSound.beep() }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("[[\(note.day?.description ?? note.title)]]", forType: .string)
    }

    @objc func revealNoteInFinder(_ sender: Any?) {
        guard let note = menuNote else { return NSSound.beep() }
        NSWorkspace.shared.activateFileViewerSelecting([session.notebook.url(for: note.path)])
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        let note = menuNote
        switch item.action {
        case #selector(showLens(_:)):
            item.state = Lens.listed.indices.contains(item.tag) && Lens.listed[item.tag] == lens && listShown ? .on : .off
        case #selector(toggleList(_:)):
            item.title = listShown ? "Hide List" : "Show List"
        case #selector(goBack(_:)): return activePane.history.canGoBack
        case #selector(goForward(_:)): return activePane.history.canGoForward
        case #selector(previousDay(_:)), #selector(nextDay(_:)):
            return activePane.ref.day != nil || GraphPaths.week(fromWeeklyPath: activePane.place.path) != nil
        case #selector(toggleInbox(_:)):
            item.title = note?.isInInbox == true ? "Take Out of Inbox" : "Add to Inbox"
            return note != nil
        case #selector(togglePinned(_:)):
            item.title = note?.pin != nil ? "Unpin" : "Pin"
            return note?.day == nil && note != nil
        case #selector(toggleTopic(_:)):
            item.state = note?.isTopic == true ? .on : .off
            return note?.day == nil && note != nil
        case #selector(togglePrivate(_:)):
            item.state = note?.isPrivate == true ? .on : .off
        case #selector(closePaneOrWindow(_:)):
            item.title = panes.count > 1 ? "Close Pane" : "Close Window"
        default: break
        }
        return true
    }

    // MARK: Scripts

    /// The window drawn to a picture.
    func snapshot(to url: URL, done: @escaping () -> Void = {}) {
        guard let view = window?.contentView else { return done() }
        Snapshot.take(view, to: url)
        done()
    }

    func chooseForScript(_ lens: Lens) { choose(lens, keepShown: true) }
    func searchForScript(_ query: String) {
        searchQuery = query
        list.query = query
        refreshList()
    }
    var activePaneForScript: NotePane { activePane }
}

/// Between two columns, over the rule there: dragged, the widths either
/// side; double-clicked, the columns even again.
final class ColumnDivider: NSView {
    static let width: CGFloat = 9
    var onBegin: (() -> Void)?
    var onDrag: ((CGFloat) -> Void)?
    var onEnd: (() -> Void)?
    var onReset: (() -> Void)?
    private var startX: CGFloat = 0

    override var mouseDownCanMoveWindow: Bool { false }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .columnResize)
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { return onReset?() ?? () }
        startX = event.locationInWindow.x
        onBegin?()
    }

    override func mouseDragged(with event: NSEvent) {
        onDrag?(event.locationInWindow.x - startX)
    }

    override func mouseUp(with event: NSEvent) {
        if event.clickCount < 2 { onEnd?() }
    }
}

/// The window's own view.
final class WindowRoot: NSView {
    var layoutHandler: (() -> Void)?
    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        layoutHandler?()
    }

    override func draw(_ dirtyRect: NSRect) {
        Ink.paper.setFill()
        bounds.fill()
    }
}
