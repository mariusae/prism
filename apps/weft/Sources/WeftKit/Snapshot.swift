#if os(macOS)
import AppKit
import PDFKit
import Prism
import PrismEditor
import PrismEmblem
import SwiftUI
import WebKit

/// Draws the app's window to a PNG, for checking it without a person at
/// it — or a screen: the window is made off screen and never shown, so
/// this works with the Mac locked.
///
///     WEFT_SNAPSHOT=out.png WEFT_OPEN="A|B" WEFT_FOLD=B WEFT_EDIT=A
///     WEFT_TYPE="[[Ch" WEFT_QUICK_OPEN=1 WEFT_SIZE=1240x860 WEFT_DARK=1
///     WEFT_DELAY=2 Weft.app/Contents/MacOS/WeftMac -GraphPath <folder>
///
/// It never syncs.
@MainActor
enum Snapshot {
    static var path: String? { ProcessInfo.processInfo.environment["WEFT_SNAPSHOT"] }
    private static var window: NSWindow?

    /// `WEFT_BENCH=1`: how long the engine and the editor take on this
    /// graph, printed, and nothing drawn.
    static func bench(store: GraphStore) {
        let clock = ContinuousClock()
        let ms = { (duration: Duration) in String(format: "%.2f ms", (Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18) * 1000) }
        let pages = (try? store.engine.allPages()) ?? []
        var sources: [(path: String, text: String)] = []
        for page in pages { if let text = (try? store.engine.read(path: page.path)) ?? nil { sources.append((page.path, text)) } }
        sources.sort { $0.text.utf8.count > $1.text.utf8.count }
        print("\(pages.count) pages")
        guard let largest = sources.first, !sources.isEmpty else { return }
        let middle = sources[sources.count / 2]
        for (name, note) in [("the largest note", largest), ("a middling note", middle)] {
            let cost = EditorBench.measure(source: note.text, theme: Ink.editorTheme)
            print(String(format: "%@ (%d bytes): open %.2f ms, read %.2f ms, dress %.2f ms, a keystroke's change %.2f ms", name, note.text.utf8.count, cost.open * 1000, cost.layout * 1000, cost.style * 1000, cost.replace * 1000))
        }
        var card: Card?
        print("opening a card (read, parse, backlinks, tags):", ms(clock.measure {
            let draft = store.draft(path: largest.path, title: "x")
            _ = try? store.engine.backlinks(path: largest.path)
            _ = try? store.engine.tagsOf(path: largest.path)
            card = Card(path: largest.path, title: draft.title)
        }))
        _ = card
        let refreshed = store.benchRefresh(middle.path)
        print("an index update of one note, counts read whole:", ms(refreshed.whole), "— only what it touched:", ms(refreshed.touched))
        let linked = (try? store.engine.backlinks(path: largest.path)) ?? []
        print("a card's foot, \(linked.count) backlinks — a page() for each:", ms(clock.measure { for link in linked { _ = try? store.engine.page(path: link.source) } }), "— titles kept:", ms(clock.measure { for link in linked { _ = store.title(of: link.source) } }))
        print("Quick Open, nothing typed (30 recent):", ms(clock.measure { _ = try? store.engine.runQuery(body: "sort: -modified\nlimit: 30", this: nil) }))
        print("Quick Open, a letter typed (names + text):", ms(clock.measure {
            _ = try? store.engine.complete(typed: "p", limit: 8)
            _ = try? store.engine.search(typed: "p", limit: 12)
        }))
        print("resolving 200 links' names:", ms(clock.measure { for page in pages.prefix(200) { _ = try? store.engine.resolve(name: page.title) } }))
    }

    static func run(store: GraphStore, actions: WindowActions) {
        if ProcessInfo.processInfo.environment["WEFT_BENCH"] != nil {
            bench(store: store)
            exit(0)
        }
        guard let path else { return }
        let environment = ProcessInfo.processInfo.environment
        let names = { (key: String) in (environment[key] ?? "").split(separator: "|").map(String.init) }
        // WEFT_SWITCH_BENCH=3: the rivers as they were left, each gone to so many times over —
        // how long each switch takes until the window is laid out and drawn, printed.
        if let rounds = Int(environment["WEFT_SWITCH_BENCH"] ?? "") {
            let frame = CGRect(x: 0, y: 0, width: 1240, height: 860)
            let window = NSWindow(contentRect: frame, styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            window.contentView = NSHostingView(rootView: ContentView(store: store, actions: actions).frame(width: frame.width, height: frame.height))
            window.setFrame(frame, display: true)
            window.orderBack(nil)
            self.window = window
            let settle = {
                window.contentView?.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.001))
                window.contentView?.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                settle()
                let clock = ContinuousClock()
                print("rivers: \(store.rivers.map { "\(store.title(of: $0)) (\($0.all.count))" }.joined(separator: ", "))")
                var times: [Int: [Double]] = [:]
                // WEFT_SWITCH_ORDER=3,7: only those, back and forth, as one goes between two.
                let order = (environment["WEFT_SWITCH_ORDER"] ?? "").split(separator: ",").compactMap { Int($0) }.filter { store.rivers.indices.contains($0) }
                for _ in 0..<rounds {
                    for index in order.isEmpty ? Array(store.rivers.indices) : order {
                        let took = clock.measure {
                            store.currentRiver = index
                            settle()
                        }
                        times[index, default: []].append(Double(took.components.attoseconds) / 1e15 + Double(took.components.seconds) * 1000)
                    }
                }
                for index in store.rivers.indices where times[index] != nil {
                    let each = times[index] ?? []
                    print(String(format: "%@: first %.1f ms, then %@", store.title(of: store.rivers[index]), each.first ?? 0, each.dropFirst().map { String(format: "%.1f", $0) }.joined(separator: " ")))
                }
                exit(0)
            }
            return
        }
        // WEFT_SAVED=Work: that saved river, shown as its file has it; else a river with nothing in it yet.
        // A new tab, not the one in front emptied: that one may be a saved river, and emptied it would be saved so.
        if let saved = environment["WEFT_SAVED"] { store.openSaved(saved) } else { store.newRiver() }
        for name in names("WEFT_OPEN").reversed() { store.open(name: name) }
        for name in names("WEFT_FOLD") {
            if let card = store.river.cards.first(where: { $0.title == name }) { store.river.toggleFold(card.id) }
        }
        // WEFT_RIVERS=3: so many rivers open, the first shown.
        if let count = Int(environment["WEFT_RIVERS"] ?? ""), count > 1 {
            for _ in 1..<count { store.newRiver() }
            store.currentRiver = 0
        }
        // WEFT_RIVER_LOOKS="Work:briefcase:blue|:star:|Reading::green": the
        // rivers' names, icons and colours, in order.
        for (index, look) in names("WEFT_RIVER_LOOKS").enumerated() where store.rivers.indices.contains(index) {
            let parts = look.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
            store.rivers[index].name = parts.first.flatMap { $0.isEmpty ? nil : $0 }
            store.rivers[index].icon = parts.count > 1 && !parts[1].isEmpty ? parts[1] : nil
            store.rivers[index].color = parts.count > 2 && !parts[2].isEmpty ? parts[2] : nil
        }
        // WEFT_NEW="words": a new note made, saying them — stamped with today, as every new note is.
        if let words = environment["WEFT_NEW"] { store.newRiver(); store.newNote(saying: words) }
        // WEFT_TODAY: today's card opened, in a river of its own.
        if environment["WEFT_TODAY"] != nil { store.newRiver(); store.open(name: Days.name(Date())) }
        // WEFT_SHOW=2: the river shown, by its place among the tabs.
        if let shown = Int(environment["WEFT_SHOW"] ?? ""), store.rivers.indices.contains(shown) { store.currentRiver = shown }
        store.river.selected = nil
        if let edit = environment["WEFT_EDIT"], let card = store.river.cards.first(where: { $0.title == edit }) {
            store.river.selected = card.id
            store.river.writing = card.id
        }

        let size = (environment["WEFT_SIZE"] ?? "1240x860").split(separator: "x").compactMap { Double($0) }
        let frame = CGRect(x: 0, y: 0, width: size.first ?? 1240, height: size.last ?? 860)
        let window = NSWindow(contentRect: frame, styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: environment["WEFT_DARK"] != nil ? .darkAqua : .aqua)
        if environment["WEFT_DIAGNOSTICS"] != nil {
            window.contentView = NSHostingView(rootView: DiagnosticsView(store: store))
        } else if environment["WEFT_QUERY_EDITOR"] != nil {
            // The query river editor alone, as its sheet shows it: for the river shown, if it has a query.
            window.contentView = NSHostingView(rootView: QueryRiverEditor(store: store, ask: store.river.query == nil ? .new : .edit(store.river)))
        } else if environment["WEFT_SETTINGS"] != nil {
            window.contentView = NSHostingView(rootView: SettingsView())
        } else if environment["WEFT_CALENDAR"] != nil {
            // The calendar alone, as its popover shows it.
            window.contentView = NSHostingView(rootView: CalendarPopover(store: store) { _ in }.background(Color.inkPaper))
        } else if environment["WEFT_PICKER"] != nil {
            // The icon and colour picker alone, as its popover shows it.
            window.contentView = NSHostingView(rootView: EmblemPicker(title: "Project Atlas", icon: .constant("map"), color: .constant("teal")).frame(width: frame.width, height: frame.height))
        } else {
            window.contentView = NSHostingView(rootView: ContentView(store: store, actions: actions).frame(width: frame.width, height: frame.height))
        }
        window.setFrame(frame, display: false)
        window.layoutIfNeeded()
        self.window = window
        // WEFT_NUMBERS: as with ⌘ held — the tabs say their numbers.
        if environment["WEFT_NUMBERS"] != nil { CommandKey.shared.changed(.command) }
        if let select = environment["WEFT_SELECT"], let card = store.river.cards.first(where: { $0.title == select }) { store.river.selected = card.id }
        // WEFT_READ_PICTURES: the pictures' words read first, as the app reads them in its own time.
        if environment["WEFT_READ_PICTURES"] != nil {
            let (engine, root) = (store.engine, store.root)
            let done = DispatchSemaphore(value: 0)
            Task.detached {
                let count = await PictureWords.readAll(engine: engine, root: root)
                FileHandle.standardError.write("read \(count) pictures\n".data(using: .utf8)!)
                done.signal()
            }
            done.wait()
        }
        // WEFT_SIDEBAR=1: the sidebar shown.
        if environment["WEFT_SIDEBAR"] != nil {
            DispatchQueue.main.async { actions.sidebar += 1 }
        }
        // WEFT_OVERVIEW: the river shown whole, its cards as tiles.
        if environment["WEFT_OVERVIEW"] != nil { DispatchQueue.main.async { actions.overview += 1 } }
        // WEFT_MENTION="Meeting|2026-11-12": that note gone to as a backlink pill goes to it — showing where it speaks of the page.
        if let pair = environment["WEFT_MENTION"]?.split(separator: "|").map(String.init), pair.count == 2, let note = store.resolve(pair[0]), let page = store.resolve(pair[1]) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { store.openMention(in: note.path, title: pair[0], of: page.path, after: store.river.selected) }
        }
        // WEFT_GO="2026-03-02|2026-03-09": each opened by its name once the river is up, a second apart, as a link or the calendar opens it.
        for (index, name) in names("WEFT_GO").enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1 + Double(index)) { withAnimation(.snappy(duration: 0.28)) { store.open(name: name, after: store.river.selected) } }
        }
        // WEFT_SCRUB=2024-07-15: the bar beside the timeline dragged to that day, at 3 seconds.
        if let day = environment["WEFT_SCRUB"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { store.river.scrub(to: day); store.river.scrubbing = false }
        }
        // WEFT_REACTIVATE=6: at so many seconds, what the app does when it is in front again, done; where the river is read, printed before and after.
        if let at = Double(environment["WEFT_REACTIVATE"] ?? "") {
            DispatchQueue.main.asyncAfter(deadline: .now() + at) {
                print("before: \(store.river.topDay ?? "-") \(String(describing: store.river.scrolled))")
                store.engine.sync()
                store.bringBackDue()
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { print("after: \(store.river.topDay ?? "-") \(String(describing: store.river.scrolled))") }
            }
        }
        // WEFT_SCROLL_BENCH=600: the river read down so many steps of 100 points — up, if less than nothing — how long each
        // takes to be laid out and drawn, and how far what shows moved other than it was scrolled, printed.
        if let steps = Int(environment["WEFT_SCROLL_BENCH"] ?? "") {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(2.5))
                func scrolls(in view: NSView) -> [NSScrollView] { ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap(scrolls) }
                func notes(in view: NSView) -> [NoteTextView] { ((view as? NoteTextView).map { [$0] } ?? []) + view.subviews.flatMap(notes) }
                guard let river = scrolls(in: window.contentView ?? NSView()).max(by: { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) }) else { return }
                // Each note in sight, by its words, and where its top stands.
                let stands = {
                    Dictionary(notes(in: river).compactMap { note -> (String, CGFloat)? in
                        let at = note.convert(note.bounds, to: nil)
                        return at.maxY > 0 && at.minY < window.frame.height && note.string.count > 12 ? (note.string, at.maxY) : nil
                    }, uniquingKeysWith: { first, _ in first })
                }
                let clock = ContinuousClock()
                var times: [Double] = [], jumps: [Double] = []
                for _ in 0..<abs(steps) {
                    let before = stands()
                    let took = clock.measure {
                        river.contentView.scroll(to: NSPoint(x: river.contentView.bounds.minX, y: river.contentView.bounds.minY + (steps < 0 ? -100 : 100)))
                        river.reflectScrolledClipView(river.contentView)
                        window.contentView?.layoutSubtreeIfNeeded()
                        window.displayIfNeeded()
                    }
                    times.append(Double(took.components.attoseconds) / 1e15 + Double(took.components.seconds) * 1000)
                    // Time for what comes after a card is drawn — what links to it — to come.
                    try? await Task.sleep(for: .milliseconds(12))
                    window.contentView?.layoutSubtreeIfNeeded()
                    // The lowest in sight before: what is being read, going up.
                    let after = stands()
                    if let lowest = before.filter({ after[$0.key] != nil }).min(by: { $0.value < $1.value }), let now = after[lowest.key] {
                        let jump = abs(Double(now - lowest.value)) - 100
                        jumps.append(jump)
                        if abs(jump) > 2 { print("  step \(times.count): \(Int(jump)), \(after.count) in sight, reading \(store.river.topDay ?? "-"), the river \(Int(river.documentView?.frame.height ?? 0)) tall") }
                    }
                }
                let sorted = times.sorted()
                let at = { (share: Double) in sorted[min(Int(Double(sorted.count) * share), sorted.count - 1)] }
                print(String(format: "scrolled %d steps to %.0f of %.0f: middling %.1f ms, 90th %.1f, 99th %.1f, worst %.1f; over 16 ms: %d; at %@", steps, river.contentView.bounds.minY, river.documentView?.frame.height ?? 0, at(0.5), at(0.9), at(0.99), sorted.last ?? 0, times.filter { $0 > 16 }.count, store.river.topDay ?? "-"))
                print("jumped: \(jumps.filter { abs($0) > 2 }.count) of \(jumps.count): \(jumps.filter { abs($0) > 2 }.prefix(40).map { Int($0) })")
            }
        }
        // WEFT_MOVE=1: the river picker, as ⇧⌘M brings it, for the card chosen.
        if environment["WEFT_MOVE"] != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                if let id = store.river.selected ?? store.river.cards.first?.id { store.movingCards = .init(ids: [id], river: store.river) }
            }
        }
        // WEFT_VIEW=Title: what that card's first line of pictures shows, looked at; WEFT_VIEW_FIND="words", found in it; WEFT_VIEW_SOUGHT="words", opened where it says them.
        if let title = environment["WEFT_VIEW"], let card = store.river.cards.first(where: { $0.title == title }) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                let lines = (store.text(of: card.path) ?? "").components(separatedBy: "\n")
                guard let pictures = lines.lazy.compactMap({ EditorPicture.all(line: $0.replacingOccurrences(of: "- ", with: "")) }).first else { return }
                store.look(at: pictures, in: card.path, title: title, finding: environment["WEFT_VIEW_SOUGHT"])
                guard let words = environment["WEFT_VIEW_FIND"] else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                    let viewer = self.window.flatMap(ViewerKeys.shown(in:)) as? ViewerModel
                    viewer?.isFinding = true
                    viewer?.typed = words
                }
            }
        }
        // WEFT_READ=Title: what that card has to read, read.
        if let title = environment["WEFT_READ"], let card = store.river.cards.first(where: { $0.title == title }) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { store.readPages(of: card.path, title: title) }
        }
        // WEFT_MENTIONS=Ada: a river of every page speaking of that one.
        if let page = environment["WEFT_MENTIONS"], let found = store.resolve(page), found.exists { DispatchQueue.main.async { store.openMentions(of: found.path) } }
        // WEFT_FIND="words": the find bar, looking for them; WEFT_FIND_STEPS=2, gone on so many times.
        if let words = environment["WEFT_FIND"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                store.finding.show()
                store.finding.typed = words
                for _ in 0..<(Int(environment["WEFT_FIND_STEPS"] ?? "") ?? 0) { store.finding.step() }
            }
        }
        if let typed = environment["WEFT_QUICK_OPEN"] {
            DispatchQueue.main.async {
                actions.typed = typed == "1" ? "" : typed
                actions.quickOpen += 1
            }
        }

        // WEFT_DELETE=Title: that card's note deleted, as its button does it — and the offer to undo shown.
        if let title = environment["WEFT_DELETE"], let card = store.river.cards.first(where: { $0.title == title }) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { store.delete(card.id, in: store.river) }
        }
        // WEFT_ARCHIVE=Title: that card's note archived from its menu — the card closed, the offer to undo shown.
        if let title = environment["WEFT_ARCHIVE"], let card = store.river.cards.first(where: { $0.title == title }) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { store.toggleArchived(path: card.path, title: card.title, closing: card.id, in: store.river) }
        }
        // WEFT_SWIPE=120: two fingers swept that far over what is 300 points down the window's middle — left, if less than nothing.
        if let far = Double(environment["WEFT_SWIPE"] ?? "") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
                let at = NSPoint(x: window.frame.width * 0.6, y: window.frame.height - 300)
                for step in 0..<10 { _ = CardSweeps.hear(step == 0 ? .began : .changed, dx: far / 10, dy: 0, at: at, in: window) }
                print("swept:", CardSweeps.hear(.ended, dx: 0, dy: 0, at: at, in: window))
            }
        }
        let delay = Double(environment["WEFT_DELAY"] ?? "") ?? 2
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            // WEFT_FOLD_LATE=A|B: those cards folded once the window is up.
            for name in names("WEFT_FOLD_LATE") {
                if let card = store.river.cards.first(where: { $0.title == name }), !card.folded { store.river.toggleFold(card.id) }
            }
            // WEFT_SCROLL=400: the river scrolled down by so many points.
            if let points = Double(environment["WEFT_SCROLL"] ?? "") {
                func scrolls(in view: NSView) -> [NSScrollView] { ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap(scrolls) }
                if let river = scrolls(in: window.contentView?.superview ?? NSView()).max(by: { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) }) {
                    let clip = river.contentView
                    clip.scroll(to: NSPoint(x: clip.bounds.minX, y: clip.bounds.minY + points))
                    river.reflectScrolledClipView(clip)
                }
                // WEFT_SWITCH=1: then to another river and back, as a tab is clicked away and back.
                if environment["WEFT_SWITCH"] != nil {
                    let here = store.currentRiver
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                        print("scrolled before: \(String(describing: store.river.scrolled))")
                        store.currentRiver = here == 0 ? 1 : 0
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                            store.currentRiver = here
                            print("scrolled after: \(String(describing: store.river.scrolled))")
                        }
                    }
                }
            }
            if let typed = environment["WEFT_TYPE"], let view = window.firstResponder as? NSTextView {
                view.insertText(typed.replacingOccurrences(of: "\\n", with: "\n"), replacementRange: view.selectedRange())
            }
            // WEFT_KEYS="cancelOperation:|moveUpAndModifySelection:": those commands, as their keys give them.
            if let view = window.firstResponder as? NSTextView {
                for key in names("WEFT_KEYS") {
                    // "cmd+]", "cmd+shift+]": a key held with ⌘, as the keyboard sends it; else a command by its name.
                    let now = window.firstResponder as? NSTextView ?? view
                    // "dump": the text being written in, and the caret, printed.
                    if key == "dump" {
                        print("dump \(now.selectedRange()) \(now.string.debugDescription)")
                        if environment["WEFT_DUMP_STYLE"] != nil, let storage = now.textStorage {
                            storage.enumerateAttributes(in: NSRange(location: 0, length: storage.length)) { attributes, range, _ in
                                let font = attributes[.font] as? NSFont
                                let paragraph = attributes[.paragraphStyle] as? NSParagraphStyle
                                print("  \(range) \((storage.string as NSString).substring(with: range).debugDescription) \(font?.fontName ?? "-") \(font?.pointSize ?? 0) spacing \(paragraph?.paragraphSpacingBefore ?? 0)/\(paragraph?.paragraphSpacing ?? 0) lh \(paragraph?.minimumLineHeight ?? 0)-\(paragraph?.maximumLineHeight ?? 0) \(attributes.keys.map(\.rawValue).filter { $0.hasPrefix("prism") })")
                            }
                        }
                        continue
                    }
                    // "type:words": words typed there, after the keys before.
                    if key.hasPrefix("type:") {
                        now.insertText(String(key.dropFirst(5)), replacementRange: now.selectedRange())
                        continue
                    }
                    // "key:125": a key by its code, pressed as the keyboard presses it — 125 is ↓, 126 ↑.
                    if key.hasPrefix("key:"), let code = UInt16(key.dropFirst(4)) {
                        for kind in [NSEvent.EventType.keyDown, .keyUp] {
                            if let event = NSEvent.keyEvent(with: kind, location: .zero, modifierFlags: [.numericPad, .function], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                            characters: code == 125 ? "\u{F701}" : "\u{F700}", charactersIgnoringModifiers: code == 125 ? "\u{F701}" : "\u{F700}", isARepeat: false, keyCode: code) {
                                window.sendEvent(event)
                            }
                        }
                        continue
                    }
                    guard key.hasPrefix("cmd+") else {
                        now.doCommand(by: Selector(key))
                        continue
                    }
                    let shifted = key.hasPrefix("cmd+shift+")
                    let character = String(key.suffix(1))
                    if let event = NSEvent.keyEvent(
                        with: .keyDown, location: .zero, modifierFlags: shifted ? [.command, .shift] : [.command], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                        characters: character, charactersIgnoringModifiers: character, isARepeat: false, keyCode: 0
                    ) {
                        _ = now.performKeyEquivalent(with: event)
                    }
                }
            }
            func editors(in view: NSView) -> [NoteTextView] {
                (view as? NoteTextView).map { [$0] } ?? view.subviews.flatMap(editors)
            }
            let notes = editors(in: window.contentView ?? NSView()).sorted { $0.convert(NSPoint.zero, to: nil).y > $1.convert(NSPoint.zero, to: nil).y }
            // WEFT_SAY="hello|hello there": words written into the first note shown as if said, each what was heard so far.
            if let said = environment["WEFT_SAY"], let note = notes.first {
                NoteDictation.rehearse(in: note, heard: said.split(separator: "|").map(String.init))
            }
            // WEFT_CARRY="0:1>1:0:0": row 1 of the first note shown, put before row 0 of the second, at depth 0.
            if let carry = environment["WEFT_CARRY"] {
                let parts = carry.split(separator: ">").map { $0.split(separator: ":").compactMap { Int($0) } }
                if parts.count == 2, parts[0].count == 2, parts[1].count == 3, notes.indices.contains(parts[0][0]), notes.indices.contains(parts[1][0]) {
                    notes[parts[1][0]].put(rows: [parts[0][1]], of: notes[parts[0][0]], before: parts[1][1], depth: parts[1][2])
                }
            }
            // WEFT_APP_CLICK=1: a click through the app, as one arrives — in the second note
            // shown, at its first line — and which card is chosen before and after, said.
            if let which = Int(environment["WEFT_APP_CLICK"] ?? ""), notes.indices.contains(which) {
                @MainActor func chosen() -> String { store.river.selected.flatMap { store.river.card($0)?.title } ?? "none" }
                print("chosen before: \(chosen())")
                let place = notes[which].convert(NSPoint(x: 40, y: 12), to: nil)
                for kind in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    if let event = NSEvent.mouseEvent(with: kind, location: place, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                        NSApp.sendEvent(event)
                    }
                }
                DispatchQueue.main.async { print("chosen after: \(chosen())") }
            }
            // WEFT_CLICK="0:12,34": a click in the first note shown, at a point of its own.
            if let click = environment["WEFT_CLICK"] {
                let parts = click.split(separator: ":")
                let at = (parts.last ?? "").split(separator: ",").compactMap { Double($0) }
                if parts.count == 2, at.count == 2, let index = Int(parts[0]), notes.indices.contains(index) {
                    let place = notes[index].convert(NSPoint(x: at[0], y: at[1]), to: nil)
                    for kind in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                        if let event = NSEvent.mouseEvent(with: kind, location: place, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                            if kind == .leftMouseDown { notes[index].mouseDown(with: event) } else { notes[index].mouseUp(with: event) }
                        }
                    }
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + (environment["WEFT_READ"] != nil ? 5 : environment["WEFT_VIEW"] != nil ? 3 : environment["WEFT_SWITCH"] != nil ? 1.6 : 0.8)) {
                guard let view = window.contentView?.superview ?? window.contentView, let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { exit(3) }
                window.layoutIfNeeded()
                view.cacheDisplay(in: view.bounds, to: bitmap)
                // PDFKit draws a page's words apart, and only on a screen that is on: here, they are drawn where it has the page.
                if let pages = (ViewerKeys.shown(in: window) as? ViewerModel)?.view { draw(pages, in: view, on: bitmap) }
                let finish = {
                    do {
                        try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                    } catch {
                        try? "could not write: \(error)\n".write(toFile: path + ".log", atomically: true, encoding: .utf8)
                        exit(4)
                    }
                    exit(0)
                }
                // A page on the web is drawn by a process of its own: its picture is asked for.
                guard let web = (ViewerKeys.shown(in: window) as? ArticleModel)?.web.view else { return finish() }
                web.takeSnapshot(with: nil) { image, _ in
                    if let image, let context = NSGraphicsContext(bitmapImageRep: bitmap) {
                        NSGraphicsContext.current = context
                        image.draw(in: upright(web.convert(web.bounds, to: view), in: view))
                        context.flushGraphics()
                    }
                    finish()
                }
            }
        }
    }

    private static func draw(_ pages: PDFView, in view: NSView, on bitmap: NSBitmapImageRep) {
        guard let context = NSGraphicsContext(bitmapImageRep: bitmap)?.cgContext else { return }
        context.clip(to: upright(pages.convert(pages.bounds, to: view), in: view))
        for page in pages.visiblePages {
            let box = page.bounds(for: .cropBox), place = upright(pages.convert(pages.convert(box, from: page), to: view), in: view)
            context.saveGState()
            context.translateBy(x: place.minX, y: place.minY)
            context.scaleBy(x: place.width / box.width, y: place.height / box.height)
            page.draw(with: .cropBox, to: context)
            context.restoreGState()
        }
    }

    /// A place in a view, counted up from its foot.
    private static func upright(_ rect: CGRect, in view: NSView) -> CGRect {
        view.isFlipped ? CGRect(x: rect.minX, y: view.bounds.height - rect.maxY, width: rect.width, height: rect.height) : rect
    }
}
#endif
