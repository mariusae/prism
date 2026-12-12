import AppKit
import Prism
import PrismEditor
import PrismKit

/// What a column is made of: blocks one under another, each as tall as it
/// says it wants to be at the column's width — a note, what links to it.
protocol ColumnBlock: NSView {
    func desiredHeight(width: CGFloat) -> CGFloat
}

/// A note, where it is read and written: the note, then what links to it,
/// the whole height of the pane — over its top, floating on glass, back and
/// forward, its name, what links to it and its menu, out of the way while
/// it is read down or typed in.
final class NotePane: NSView {
    let session: Session
    private(set) var history: PaneHistory
    var place: PanePlace { history.current }
    var ref: NoteRef { place.ref }

    /// Clicked or typed in: the pane worked in.
    var onActivate: ((NotePane) -> Void)?
    /// Somewhere else: the window's list and state caught up.
    var onMoved: ((NotePane) -> Void)?
    /// A link followed, or a note named: `beside`, in the other pane.
    var onOpenURL: ((URL, NotePane, _ beside: Bool) -> Void)?
    var onOpenPath: ((String, NotePane, _ beside: Bool) -> Void)?
    var onOpenName: ((String, NotePane, _ beside: Bool) -> Void)?
    /// Its × clicked: closed, the other pane left.
    var onClose: ((NotePane) -> Void)?
    /// Its name clicked, or ⌘K: the way to go anywhere, dropped from the name.
    var onGoTo: ((NotePane, NSView) -> Void)?
    /// Related's + clicked: another note to relate this one to, asked for.
    var onRelate: ((NotePane) -> Void)?
    /// Notes to review, or the sync failed: its warning clicked.
    var onStatus: ((NSView) -> Void)?

    private let chrome = PaneChrome()
    /// Under the floating controls, once anything has gone up under them: the page fading out.
    private let edge = EdgeFade()
    private let scroll = NSScrollView()
    private let document = FlippedView()
    private var blocks: [ColumnBlock] = []
    private(set) var note: NoteView?
    /// Under the note: what it is related to, and what links to it.
    private var relatedBlock: RelatedBlock?
    private var linkedHeader: InlineBacklinksHeader?
    private var linked: [BacklinkBlock] = []
    /// What the cards under the note were made from: made again only when it changes.
    private var shownLinks: [String: [[UInt32]]]?
    private var shownRelated: [RelatedNote]?
    /// What links here changed while it was typed in: made again once the keyboard leaves.
    private var linkedStale = false

    override var isFlipped: Bool { true }

    var isActive = false
    /// Room at the left of the controls: the window's buttons, over this pane.
    var leading: CGFloat = 0 { didSet { if leading != oldValue { chrome.leading = leading } } }
    /// Something to look at — notes to review, a sync gone wrong — said by a warning.
    var status: String? { didSet { if status != oldValue { chrome.status = status } } }
    /// Beside another pane, on its right: a rule between them.
    var ruledLeft = false { didSet { leftRule.isHidden = !ruledLeft } }
    private let leftRule = RuleView()
    var closable = false { didSet { chrome.closable = closable } }

    init(session: Session, place: PanePlace) {
        self.session = session
        history = PaneHistory(place)
        super.init(frame: .zero)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.contentView.drawsBackground = false
        scroll.documentView = document
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification,
                                               object: scroll.contentView)
        addSubview(scroll)
        edge.isHidden = true
        addSubview(edge)
        addSubview(chrome)
        leftRule.isHidden = true
        addSubview(leftRule)
        chrome.onBack = { [weak self] in self?.goBack() }
        chrome.onForward = { [weak self] in self?.goForward() }
        chrome.onMenu = { [weak self] button in self?.showMenu(from: button) }
        chrome.onClose = { [weak self] in
            guard let self else { return }
            onClose?(self)
        }
        chrome.onTitle = { [weak self] view in
            guard let self else { return }
            onActivate?(self)
            onGoTo?(self, view)
        }
        chrome.onStep = { [weak self] by in self?.stepDay(by) }
        chrome.onLinked = { [weak self] in self?.scrollToLinked() }
        chrome.onStatus = { [weak self] view in self?.onStatus?(view) }
        NotificationCenter.default.addObserver(self, selector: #selector(typed(_:)), name: NSText.didChangeNotification, object: nil)
        show()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    // MARK: Where it is

    /// Somewhere new, with a way back.
    func go(_ place: PanePlace) {
        guard place != history.current else { return focusNote() }
        saveScroll()
        history.go(place)
        show()
        onMoved?(self)
    }

    /// Where it is changed in place — another day of the week — no way back to it.
    func replace(_ place: PanePlace) {
        guard place != history.current else { return }
        saveScroll()
        history.replace(place)
        show()
        onMoved?(self)
    }

    func goBack() {
        saveScroll()
        guard history.goBack() != nil else { return NSSound.beep() }
        show()
        onMoved?(self)
    }

    func goForward() {
        saveScroll()
        guard history.goForward() != nil else { return NSSound.beep() }
        show()
        onMoved?(self)
    }

    /// A day before or after, in place.
    func stepDay(_ by: Int) {
        guard let day = ref.day ?? GraphPaths.week(fromWeeklyPath: place.path)?.monday else { return NSSound.beep() }
        replace(PanePlace(.day(day.adding(by))))
    }

    /// History put back as it was left.
    func restore(_ history: PaneHistory) {
        self.history = history
        show()
    }

    // MARK: Shown

    private func show() {
        let ref = ref
        if let note, note.ref != ref { letGo(note) }
        blocks.forEach { if !($0 is NoteView) { $0.removeFromSuperview() } }
        let view = note ?? makeView(ref)
        note = view
        blocks = [view]
        clearLinked()
        showLinked()
        updateBar()
        needsLayout = true
        layoutSubtreeIfNeeded()
        relayout()
        scroll(toY: CGFloat(scrollOffsets[ref.path] ?? 0), animated: false)
        if isActive { focusNote() }
    }

    /// The keyboard in the note.
    func focusNote() {
        guard window != nil else { return }
        note?.focus()
    }

    private func makeView(_ ref: NoteRef) -> NoteView {
        let view = NoteView(ref: ref, draft: session.draft(ref.path), metrics: session.metrics)
        view.onHeightChange = { [weak self] _ in self?.setNeedsRelayout() }
        wire(view.editor)
        document.addSubview(view)
        return view
    }

    /// An editor in the pane — the note's, a card's — told where its links lead.
    private func wire(_ editor: EditorHost) {
        editor.pageExists = { [weak self] name in self?.session.notebook.resolve(name)?.exists ?? false }
        editor.linkLabel = { [weak self] name in
            guard let self, let path = session.notebook.resolve(name)?.path, let page = session.notebook.page(path), page.isUntitled else { return nil }
            return page.title
        }
        editor.offers = { [weak self] completion in self?.offers(completion) ?? [] }
        editor.onFollow = { [weak self] link, beside in self?.follow(link, beside: beside) }
    }

    // MARK: What links here

    /// The notes this one is related to without a link in its words: those
    /// its `related:` names, then those naming it in theirs.
    private func relatedNotes() -> [RelatedNote] {
        let notebook = session.notebook
        var notes = (notebook.entry(ref.path)?.related ?? []).map { name -> RelatedNote in
            let found = notebook.resolve(name)
            return RelatedNote(name: name, path: found?.exists == true ? found?.path : nil, isOwn: true)
        }
        for link in notebook.backlinks(to: ref.path) where link.field == "related" && link.source != ref.path {
            guard !notes.contains(where: { $0.path == link.source }) else { continue }
            notes.append(RelatedNote(name: session.name(of: link.source).title, path: link.source, isOwn: false))
        }
        return notes
    }

    /// The notes linking here from their words, newest first, each with the
    /// places it links from: a row each, none inside another.
    private func linkingPlaces() -> [(path: String, rows: [[UInt32]])] {
        // Newest first, as the old outline had them: a day by its own date, any other note by when it was written in.
        func recency(_ page: PageInfo) -> Date {
            if let day = GraphPaths.day(fromDailyPath: page.path), let date = day.date { return date }
            return Date(timeIntervalSince1970: TimeInterval(page.modified ?? page.created ?? 0))
        }
        let linking: [LinkedFrom] = ((try? session.notebook.engine.linkedFrom(path: ref.path)) ?? [])
            .filter { !$0.page.path.hasPrefix("templates/") }
        let dated: [(source: LinkedFrom, when: Date)] = linking.map { ($0, recency($0.page)) }
        let found: [LinkedFrom] = dated.sorted { a, b in
            a.when != b.when ? a.when > b.when : a.source.page.path < b.source.page.path
        }.map(\.source)
        return found.compactMap { source in
            var rows: [[UInt32]] = []
            for link in source.links where link.field == nil && !link.row.isEmpty {
                if rows.contains(where: { link.row.starts(with: $0) }) { continue }
                rows.append(link.row)
            }
            return rows.isEmpty ? nil : (source.page.path, rows)
        }
    }

    private func clearLinked() {
        relatedBlock?.removeFromSuperview()
        linkedHeader?.removeFromSuperview()
        linked.forEach { $0.removeFromSuperview() }
        for card in linked { card.editors.forEach { $0.save() } }
        relatedBlock = nil
        linkedHeader = nil
        linked = []
        shownLinks = nil
        shownRelated = nil
        blocks = blocks.filter { $0 is NoteView }
    }

    /// Under the note: what it is related to, then a card for each note
    /// linking to it — made again only when what they show has changed.
    private func showLinked() {
        guard let note else { return }
        let places = linkingPlaces()
        let related = relatedNotes()
        let links = Dictionary(places.map { ($0.path, $0.rows) }, uniquingKeysWith: { a, _ in a })
        if links == shownLinks, related == shownRelated { return }
        // Not while typed in there: once the keyboard leaves.
        if linked.contains(where: { $0.editors.contains(where: \.isFocused) }) {
            linkedStale = true
            return
        }
        clearLinked()
        shownLinks = links
        shownRelated = related
        var blocks: [ColumnBlock] = [note]
        if !related.isEmpty {
            let block = RelatedBlock(related, metrics: session.metrics)
            block.onOpen = { [weak self] other, beside in
                guard let self, let path = other.path else {
                    if let self { self.onOpenName?(other.name, self, beside) }
                    return
                }
                onOpenPath?(path, self, beside)
            }
            block.onUnrelate = { [weak self] other in self?.unrelate(other) }
            block.onAdd = { [weak self] _ in
                guard let self else { return }
                onRelate?(self)
            }
            document.addSubview(block)
            relatedBlock = block
            blocks.append(block)
        }
        if !places.isEmpty {
            let header = InlineBacklinksHeader(count: places.count, metrics: session.metrics)
            document.addSubview(header)
            linkedHeader = header
            let cards = places.compactMap(makeCard)
            linked = cards
            blocks += [header] + cards
        }
        self.blocks = blocks
        updateBar()
        relayout()
    }

    /// Down to what links here: the capsule's ↩ clicked.
    private func scrollToLinked() {
        guard let linkedHeader else { return }
        scroll(toY: linkedHeader.frame.minY, animated: true)
    }

    /// A card of the places a note links here from, written in here, and so there.
    private func makeCard(_ source: (path: String, rows: [[UInt32]])) -> BacklinkBlock? {
        let editors = source.rows.compactMap { row -> (trail: [String], editor: EditorHost)? in
            let draft = Draft(notebook: session.notebook, path: source.path, place: row)
            guard !draft.isPlaceGone else { return nil }
            let editor = EditorHost(draft: draft, metrics: session.metrics)
            wire(editor)
            draft.onReload = { [weak editor] in editor?.reload() }
            editor.onHeightChange = { [weak self] in self?.setNeedsRelayout() }
            editor.onFocus = { [weak self] focused in
                guard let self, !focused, linkedStale else { return }
                linkedStale = false
                DispatchQueue.main.async { [weak self] in self?.showLinked() }
            }
            return (draft.editor.focusTrail().filter { !$0.isEmpty }, editor)
        }
        guard !editors.isEmpty else { return nil }
        let name = session.name(of: source.path)
        let key = "BacklinkFolded." + [session.notebook.root.path, ref.path, source.path].joined(separator: "|")
        let card = BacklinkBlock(path: source.path, places: editors, name: name.title, detail: name.detail,
                                 folded: UserDefaults.standard.bool(forKey: key), metrics: session.metrics, face: session.face)
        card.onFold = { [weak self] folded in
            UserDefaults.standard.set(folded ? true : nil, forKey: key)
            self?.relayout()
        }
        card.onOpen = { [weak self] beside in
            guard let self else { return }
            onOpenPath?(source.path, self, beside)
        }
        document.addSubview(card)
        return card
    }

    /// Two notes related no longer: taken out of whichever's frontmatter names the other.
    /// Related to another note: named in this one's `related:`, as a link to it would name it.
    func relate(to other: String) {
        guard other != ref.path, !relatedNotes().contains(where: { $0.path == other }) else { return }
        let name = session.entry(other)?.linkText ?? GraphPaths.day(fromDailyPath: other)?.description ?? session.name(of: other).title
        change(ref.path) { $0 + [name] }
    }

    private func unrelate(_ other: RelatedNote) {
        if other.isOwn {
            let names = Set([other.name] + (other.path.map(names(of:)) ?? []))
            change(ref.path) { $0.filter { !names.contains($0) } }
        } else if let path = other.path {
            let names = Set(names(of: ref.path))
            change(path) { $0.filter { !names.contains($0) } }
        }
    }

    /// What a note answers to: its title, its aliases, its file's name.
    private func names(of path: String) -> [String] {
        let entry = session.entry(path)
        return [entry?.title, ((path as NSString).lastPathComponent as NSString).deletingPathExtension].compactMap { $0 } + (entry?.aliases ?? [])
    }

    /// A note's `related:` changed, and written.
    private func change(_ path: String, _ edit: ([String]) -> [String]) {
        let draft = session.draft(path)
        let now = edit(session.entry(path)?.related ?? [])
        if now.isEmpty { _ = draft.editor.removeField(key: "related") } else { draft.editor.setListField(key: "related", values: now) }
        draft.changed()
        draft.saveNow()
        draft.onReload?()
        session.notesChanged([path])
    }

    private func letGo(_ view: NoteView) {
        view.save()
        view.removeFromSuperview()
        note = nil
    }

    /// The pages offered for a link being typed: those the words name.
    private func offers(_ completion: BodyCompletion) -> [EditorOffer] {
        session.notebook.complete(completion.typed, limit: 8).map { page in
            EditorOffer(name: page.linkText, title: page.title, symbol: page.path.hasPrefix("daily/") ? "calendar" : "doc.text")
        }
    }

    private func follow(_ link: EditorLink, beside: Bool) {
        switch link {
        case .page(let name): onOpenName?(name, self, beside)
        case .web(let address): if let url = URL(string: address) { onOpenURL?(url, self, beside) }
        case .tag: break
        }
    }

    private func updateBar() {
        let ref = ref
        let (title, detail) = Self.name(of: ref, session: session)
        chrome.show(title: title, detail: detail, icon: session.entry(ref.path)?.icon, metrics: session.metrics)
        chrome.canGoBack = history.canGoBack
        chrome.canGoForward = history.canGoForward
        chrome.isDay = ref.day != nil || GraphPaths.week(fromWeeklyPath: ref.path) != nil
        chrome.face = nil
        chrome.linkedCount = linked.isEmpty ? nil : linked.count
        chrome.canRead = false
        if ref != barRef {
            setTucked(false)
            barRef = ref
        }
        needsLayout = true
    }

    /// The note the bar was last shown for.
    private var barRef: NoteRef?

    /// What the bar calls a note: a day as people say it, its date beside;
    /// a week by its days; any other note its title, and how long ago.
    static func name(of ref: NoteRef, session: Session) -> (String, String?) {
        if let week = GraphPaths.week(fromWeeklyPath: ref.path) { return ("Week \(week.week)", DayNames.weekRange(week)) }
        guard let day = ref.day, let date = day.date else {
            let entry = session.entry(ref.path)
            return (session.name(of: ref.path).title, entry.map { DayNames.ago($0.modified) })
        }
        let today = Day.today
        func format(_ template: String) -> String {
            let formatter = DateFormatter()
            formatter.setLocalizedDateFormatFromTemplate(template)
            return formatter.string(from: date)
        }
        let near = (today.adding(-6)...today.adding(6)).contains(day)
        let name = day == today ? "Today" : day == today.adding(-1) ? "Yesterday" : day == today.adding(1) ? "Tomorrow"
            : format(near ? "EEEE" : day.year == today.year ? "MMMMd" : "MMMMdyyyy")
        return (name, format(day.year == today.year ? "EEEEMMMMd" : "EEEEMMMMdyyyy"))
    }

    // MARK: Changes from elsewhere

    /// Notes changed on disk: those shown, as they now are.
    func notesChanged(_ paths: Set<String>) {
        for card in linked where paths.contains(card.path) { card.editors.forEach { $0.draft.fileChanged() } }
        showLinked()
        updateBar()
        relayout()
    }

    func typographyChanged() {
        note?.metrics = session.metrics
        clearLinked()
        showLinked()
        updateBar()
        relayout()
    }

    func saveNotes() {
        note?.save()
        for card in linked { card.editors.forEach { $0.save() } }
        saveScroll()
    }

    // MARK: Its menu

    private func showMenu(from button: NSView) {
        onActivate?(self)
        guard let menu = NSApp.mainMenu?.items.first(where: { $0.submenu?.title == "Note" })?.submenu?.copy() as? NSMenu else { return }
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Sync Now", action: #selector(PrismWindow.syncNow(_:)), keyEquivalent: ""))
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 4), in: button)
    }

    /// Where ⌘K drops from: the name's capsule.
    var titleAnchor: NSView { chrome.titleCapsule }

    // MARK: Out of the way

    private var lastScrollY: CGFloat = 0
    private var travel: CGFloat = 0

    /// The floating controls tucked away — read down, typed in — or back.
    private func setTucked(_ tucked: Bool) {
        chrome.setTucked(tucked)
        edge.isHidden = scroll.contentView.bounds.minY <= 2 || tucked
    }

    /// Typed in: the controls out of the way of the writing.
    @objc private func typed(_ note: Notification) {
        guard let view = note.object as? NSView, view.isDescendant(of: self) else { return }
        setTucked(true)
    }

    /// The pointer moved: up to the pane's top, the controls back.
    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        if chrome.isTucked, convert(event.locationInWindow, from: nil).y < PaneChrome.height + 16 { setTucked(false) }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.filter { $0.owner === self }.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    // MARK: Layout

    override func layout() {
        super.layout()
        // The page the whole height: the controls float over its top.
        chrome.frame = NSRect(x: 0, y: 0, width: bounds.width, height: PaneChrome.height)
        edge.frame = NSRect(x: 0, y: 0, width: bounds.width, height: PaneChrome.height + 18)
        scroll.frame = bounds
        leftRule.frame = NSRect(x: 0, y: 0, width: 1, height: bounds.height)
        relayout()
    }

    private var relayoutPending = false

    private func setNeedsRelayout() {
        guard !relayoutPending else { return }
        relayoutPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            relayoutPending = false
            relayout()
        }
    }

    /// The blocks one under another.
    func relayout() {
        let width = scroll.contentSize.width
        guard width > 0 else { return }
        // Under the floating controls, to begin with.
        var y: CGFloat = PaneChrome.height - 8
        for block in blocks {
            let height = block.desiredHeight(width: width)
            let frame = NSRect(x: 0, y: y, width: width, height: height)
            if block.frame != frame { block.frame = frame }
            y += height
        }
        y += 160
        let size = NSSize(width: width, height: max(y, scroll.contentSize.height))
        if document.frame.size != size { document.setFrameSize(size) }
    }

    func scroll(toY y: CGFloat, animated: Bool) {
        let target = NSPoint(x: 0, y: max(0, min(y, document.frame.height - scroll.contentSize.height)))
        if animated {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.25
                scroll.contentView.animator().setBoundsOrigin(target)
            }
        } else {
            scroll.contentView.scroll(to: target)
        }
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    /// Read down: the controls tucked away; read back up, or at the top, back.
    @objc private func scrolled() {
        let y = scroll.contentView.bounds.minY
        let delta = y - lastScrollY
        lastScrollY = y
        guard delta != 0 else { return }
        if y <= 2 {
            travel = 0
            return setTucked(false)
        }
        travel = (delta > 0) == (travel > 0) ? travel + delta : delta
        if travel > 24 { setTucked(true) } else if travel < -12 { setTucked(false) } else { edge.isHidden = chrome.isTucked }
    }

    /// Where each note was scrolled to, as it was left.
    private var scrollOffsets: [String: Double] {
        get { UserDefaults.standard.dictionary(forKey: "Scroll") as? [String: Double] ?? [:] }
        set { if !Session.scripted { UserDefaults.standard.set(newValue, forKey: "Scroll") } }
    }

    private func saveScroll() {
        scrollOffsets[ref.path] = Double(scroll.contentView.bounds.minY)
    }

    /// Whether a note is shown here.
    func shows(_ ref: NoteRef) -> Bool { note?.ref == ref }

    override func mouseDown(with event: NSEvent) {
        onActivate?(self)
        super.mouseDown(with: event)
    }
}
