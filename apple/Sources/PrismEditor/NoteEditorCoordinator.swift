import Prism
import SwiftUI

#if os(macOS)
import AppKit
#else
import UIKit
#endif

// The editor's work, which is the same on every platform: what was typed
// is handed to the note, the view is made to show what the note then
// says, and it is dressed as what it means. What it asks of the text view
// — an `NSTextView` on the Mac, a `UITextView` on a phone — each
// `NoteTextView` answers under the same names (`noteStorage`, `caret`,
// `isWriting`, …), beside the view itself.
extension NoteEditorView {
    @MainActor
    public final class Coordinator: NSObject {
        var parent: NoteEditorView
        weak var view: NoteTextView?
        /// What the editor shows, as the view last agreed it with it.
        private(set) var shown = ""
        private(set) var layout = BodyLayout(lines: [], runs: [])
        private var revealed = Set<Int>()
        private(set) var isApplying = false
        /// The selection as it last was: which way a caret moved, to step it past a link whole.
        var lastSelection = NSRange(location: 0, length: 0)

        init(_ parent: NoteEditorView) { self.parent = parent }

        /// The rows a picture or a link's card stands in place of, whole:
        /// chosen as things, by a click or a key, never written in.
        private(set) var standIns = Set<Int>()
        /// Which of them is chosen, if one is: what draws its ring.
        let blockChoice = BlockChoice()

        var editor: NoteEditor { parent.editor }

        /// Whether the view shows something the note has yet to take: so
        /// between a change in it and `typed`.
        var isBehind: Bool { view.map { $0.shownText != shown } ?? false }

        // MARK: Folds

        /// The rows folded, as the app last heard of them.
        private var knownFolds: [EditorFoldedRow] = []

        /// Which rows are folded is the note's own to remember, written
        /// in its file; an app that says nothing of them (`nil`) leaves
        /// them as the note has them. One that still holds folds from
        /// before notes kept their own hands them over: they are folded
        /// with the note's, and the app is told (`onFolds`) they were
        /// taken. Says whether what the note shows changed, and so must
        /// be shown again.
        func takeFolds(anew: Bool) -> Bool {
            guard let rows = parent.foldedRows, !rows.isEmpty else {
                knownFolds = editor.foldedRows()
                return false
            }
            let changed = editor.setFoldedRows(rows: editor.foldedRows() + rows)
            knownFolds = editor.foldedRows()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.parent.onFolds(self.knownFolds)
                if changed { self.parent.onChange() }
            }
            return changed
        }

        /// Tells the app which rows are folded, when that is no longer
        /// what it knows: one was folded, or the note changed around one.
        private func tellFolds() {
            let now = editor.foldedRows()
            guard now != knownFolds else { return }
            knownFolds = now
            parent.onFolds(now)
        }

        /// The labels the editor was last given: what each link to a page is shown as.
        private var givenLabels: [String: String]?

        /// Tells the editor what each link to a page is shown as — its page's title, a river's
        /// name — so that it shows them as words, which wrap. Whether that changed what it shows.
        @discardableResult
        func giveLabels() -> Bool {
            let labels = editor.labels(parent.linkLabel)
            guard labels != givenLabels else { return false }
            givenLabels = labels
            editor.setLinkLabels(labels: labels)
            return true
        }

        /// Shows the editor's note from scratch.
        func load() {
            guard let view, let storage = view.noteStorage else { return }
            giveLabels()
            shown = editor.text()
            if storage.string != shown {
                isApplying = true
                let caret = min(view.caret.location, (shown as NSString).length)
                storage.replaceCharacters(in: NSRange(location: 0, length: storage.length), with: shown)
                view.caret = NSRange(location: caret, length: 0)
                isApplying = false
            }
            restyle()
        }

        /// The caret put where the app asked — once the view is in a window
        /// and laid out — and brought into sight; the app told it is taken.
        func go(to location: Int) {
            DispatchQueue.main.async { [weak self] in
                guard let self, let view = self.view, view.window != nil else { return }
                let at = NSRange(location: min(location, view.noteStorage?.length ?? 0), length: 0)
                view.caret = at
                view.scrollRangeToVisible(at)
                self.parent.onCaretTaken()
            }
        }

        /// Marks what the app says is found, and brings the one gone to into sight.
        func showMarks(goingTo: Bool) {
            guard let view, let manager = view.noteLayout as? BodyLayoutManager else { return }
            let length = (view.noteStorage?.length ?? 0)
            manager.found = parent.marks.filter { NSMaxRange($0) <= length }
            manager.foundAt = parent.markAt.flatMap { parent.marks.indices.contains($0) ? parent.marks[$0] : nil }
            #if os(macOS)
            view.needsDisplay = true
            #else
            view.setNeedsDisplay()
            #endif
            guard goingTo, let at = manager.foundAt else { return }
            #if os(macOS)
            view.scrollRangeToVisible(at)
            #else
            // The text view does not scroll — the river it is in does: brought into sight there, in its middle.
            DispatchQueue.main.async { [weak view] in
                guard let view, let start = view.position(from: view.beginningOfDocument, offset: at.location),
                      let end = view.position(from: start, offset: at.length), let range = view.textRange(from: start, to: end) else { return }
                var river: UIView? = view.superview
                while let next = river, !(next is UIScrollView) { river = next.superview }
                guard let scroll = river as? UIScrollView else { return }
                let rect = view.convert(view.firstRect(for: range), to: scroll)
                let sight = scroll.bounds.height - scroll.adjustedContentInset.top - scroll.adjustedContentInset.bottom
                scroll.scrollRectToVisible(rect.insetBy(dx: 0, dy: -max((sight - rect.height) / 2, 0)), animated: true)
            }
            #endif
        }

        /// Whether any of the app's views stand in the note: a picture, a query's findings.
        var hasBlocks: Bool { !hosts.isEmpty }
        /// The view's width when the app's views were last placed: at
        /// another, the lines above them break elsewhere, and they are
        /// placed again — the first time too, for a view placed before it
        /// knew how wide it would be.
        var blocksPlacedFor: CGFloat = -1
        /// The width it is about to be given, while it has none of its own.
        private var widthToCome: CGFloat = 0

        /// Asked how tall it is at a width before it has been given one: its blocks are
        /// laid out for that one, or a picture in it would be as tall as it is in no room
        /// at all, and everything under it would move a moment after it was drawn.
        func makeRoom(for width: CGFloat) {
            guard let view, hasBlocks, view.bounds.width <= 0, !isApplying, abs(width - blocksPlacedFor) > 0.5 else { return }
            widthToCome = width
            // The text in lines as wide, first: where a block stands is read from them.
            _ = view.height(forWidth: width)
            restyle()
        }

        /// Dresses the text again, as the editor reads it.
        func restyle() {
            guard let view, let storage = view.noteStorage, let manager = view.noteLayout as? BodyLayoutManager else { return }
            // A page linked to has another title now: the text that shows it is made again.
            if !isApplying, givenLabels != nil, giveLabels(), editor.text() != shown { return load() }
            var styler = BodyStyler(theme: parent.theme, pageExists: parent.pageExists, linkLabel: parent.linkLabel, linkIcon: parent.linkIcon)
            // A row's own Markdown: the view shows its words, not how they are written.
            let editor = self.editor
            styler.rowMarkdown = { row in editor.rowMarkdown(row: UInt32(row)) }
            styler.pageArchived = parent.pageArchived
            layout = editor.layout()
            let writing = view.isWriting
            revealed = writing ? BodyStyler.revealed(layout, selection: view.caret) : []
            isApplying = true
            styler.prose = parent.prose
            styler.isWriting = writing
            manager.prose = parent.prose
            manager.theme = parent.theme
            manager.lines = layout.lines
            manager.isWriting = writing
            manager.lead = parent.lead
            if !parent.prose, let first = layout.lines.first, case .item(let number, let done, _) = first.kind, number == nil, done == nil, first.depth <= 1 {
                manager.leadStart = Int(first.start)
            } else {
                manager.leadStart = nil
            }
            styler.leadStart = parent.lead == nil ? nil : manager.leadStart
            styler.style(storage, layout: layout, revealed: revealed)
            let replaced = placeBlocks(in: view, storage: storage)
            // A row an app's view stands in place of keeps its mark — its bullet, its
            // box — only when it is a row of a list: a picture, a link's card, is one row
            // of it, and its mark stands beside the view's top. A query, a fence, has none.
            // …nor a typed row with nothing in it, while the note is only read.
            let isItem = { (line: BodyLine) -> Bool in
                if case .item = line.kind { return true }
                return false
            }
            manager.rows = layout.lines.enumerated().filter { (!replaced.contains($0.offset) || isItem($0.element)) && (writing || !BodyStyler.isEmptyTyped($0.element)) }.map(\.element)
            manager.pictured = Set(layout.lines.enumerated().filter { replaced.contains($0.offset) && isItem($0.element) }.map(\.element.start))
            view.typingAttributes = typingAttributes(styler)
            isApplying = false
            view.redraw()
            reportHeight()
            // A note with nothing written yet has its first row's mark drawn by the view: see `drawEmptyRow`.
            #if os(macOS)
            view.needsDisplay = true
            #else
            view.setNeedsDisplay()
            #endif
            placeTitleChip()
        }

        // MARK: The first line, offered as the title

        /// The first line with words, if the note is one to be titled by it.
        private var titleLine: BodyLine? {
            guard parent.offersTitle, editor.firstLine() != nil else { return nil }
            return layout.lines.first { $0.kind != .blank }
        }

        /// Whether Return here should make the first line the title: at
        /// the end of a first line written as a heading.
        func titlesByReturn() -> Bool {
            guard let view, let line = titleLine, case .heading(let level) = line.kind, level == 1 else { return false }
            let selection = view.caret
            return selection.length == 0 && selection.location == Int(line.end)
        }

        /// Shows "Title" at the first line's end while the caret is in
        /// that line, and puts it away otherwise.
        func placeTitleChip() {
            guard let view else { return }
            guard let line = titleLine, view.isWriting, line.end > line.start,
                  view.caret.length == 0, (Int(line.start)...Int(line.end)).contains(view.caret.location),
                  let manager = view.noteLayout, let container = view.noteContainer
            else { return view.hideTitleChip() }
            let glyphs = manager.glyphRange(forCharacterRange: NSRange(location: Int(line.start), length: Int(line.end - line.start)), actualCharacterRange: nil)
            guard glyphs.length > 0 else { return view.hideTitleChip() }
            manager.ensureLayout(forGlyphRange: glyphs)
            let last = NSMaxRange(glyphs) - 1
            let used = manager.lineFragmentUsedRect(forGlyphAt: last, effectiveRange: nil)
            let end = manager.boundingRect(forGlyphRange: NSRange(location: last, length: 1), in: container)
            view.showTitleChip(after: CGPoint(x: end.maxX + view.containerOrigin.x + 8, y: used.midY + view.containerOrigin.y))
        }

        // MARK: Blocks drawn by the app

        private var hosts: [String: BlockHost] = [:]
        /// The lines with pictures among their words, and where in the
        /// text each picture is written: such a line keeps its words, and
        /// its pictures are shown under it.
        private var among: [Int: [NSRange]] = [:]

        /// The fenced blocks in what is shown: each with the lines it takes.
        private func blocks(in text: NSString) -> [(block: EditorBlock, lines: ClosedRange<Int>, range: NSRange)] {
            var found: [(EditorBlock, ClosedRange<Int>, NSRange)] = []
            among = [:]
            let part = { (range: NSRange) in text.substring(with: range) }
            // A block of code is one row: the view shows its code, its lines parted by U+2028;
            // what it is written in — its fence's info — is in its Markdown.
            for (index, line) in layout.lines.enumerated() where line.kind == .code {
                let range = NSRange(location: Int(line.start), length: Int(line.end - line.start))
                let fence = (editor.rowMarkdown(row: UInt32(index)) ?? "").split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
                let info = fence.trimmingCharacters(in: CharacterSet(charactersIn: "`~ "))
                found.append((EditorBlock(info: info, source: part(range).replacingOccurrences(of: "\u{2028}", with: "\n")), index...index, range))
            }
            // A row shown as the card of its link, its words a link alone: the card, in its place.
            var cards = Set<Int>()
            // What a row is written as: its Markdown — the view shows only its words.
            let written = { (index: Int, _: NSRange) -> String in
                self.editor.rowMarkdown(row: UInt32(index)) ?? ""
            }
            for (index, line) in layout.lines.enumerated() where line.isCard {
                let range = NSRange(location: Int(line.content), length: max(Int(line.end) - Int(line.content), 0))
                guard NSMaxRange(range) <= text.length, let link = EditorBlock.cardLink(written(index, range)) else { continue }
                cards.insert(index)
                found.append((EditorBlock(info: EditorBlock.card, source: link), index...index, NSRange(location: Int(line.start), length: Int(line.end - line.start))))
            }
            // A row that is only pictures — one, or several.
            for (index, line) in layout.lines.enumerated() where line.kind != .fence && line.kind != .code && !cards.contains(index) {
                let range = NSRange(location: Int(line.content), length: max(Int(line.end) - Int(line.content), 0))
                guard range.length > 0, NSMaxRange(range) <= text.length else { continue }
                let words = written(index, range)
                guard words.contains("![") else { continue }
                guard EditorPicture.all(line: words) != nil else {
                    // Pictures among words: the words stay, and the pictures are shown under them.
                    let pictures = EditorPicture.among(line: words)
                    guard !pictures.isEmpty else { continue }
                    // Where they are in the view: each one character, as its run says.
                    among[index] = layout.runs.filter { run in
                        guard case .image = run.kind else { return false }
                        return Int(run.start) >= range.location && Int(run.end) <= NSMaxRange(range)
                    }.map { NSRange(location: Int($0.start), length: Int($0.end - $0.start)) }
                    found.append((EditorBlock(info: EditorBlock.picture, source: pictures.map(\.picture.line).joined(separator: " ")), index...index, NSRange(location: Int(line.start), length: Int(line.end - line.start))))
                    continue
                }
                let block = EditorBlock(info: EditorBlock.picture, source: words) { [weak self] rewritten in self?.rewrite(line: index, as: rewritten) }
                found.append((block, index...index, NSRange(location: Int(line.start), length: Int(line.end - line.start))))
            }
            return found
        }

        /// Writes other words on a line, in place of its own: a picture's new size.
        private func rewrite(line index: Int, as words: String) {
            guard layout.lines.indices.contains(index), let view, !view.isComposing else { return }
            let line = layout.lines[index]
            var edit = editor.replace(start: line.content, end: line.end, replacement: words)
            // The caret stays where it was: nothing was typed.
            let kept = view.caret
            edit.selectionStart = UInt32(kept.location)
            edit.selectionEnd = UInt32(NSMaxRange(kept))
            settle(edit)
        }

        /// Puts the app's views where the blocks they stand for are
        /// written, and folds those blocks' own lines away under them.
        @discardableResult
        private func placeBlocks(in view: NoteTextView, storage: NSTextStorage) -> Set<Int> {
            guard let manager = view.noteLayout, let container = view.noteContainer else { return [] }
            var replaced = Set<Int>()
            var standing = Set<Int>()
            defer { standIns = standing }
            var used = Set<String>()
            var placed: [(host: BlockHost, range: NSRange, indent: CGFloat)] = []
            let room = view.bounds.width > 0 ? view.bounds.width : widthToCome
            let width = max(room - view.sideInset * 2, 120)
            blocksPlacedFor = room
            for (index, found) in blocks(in: storage.string as NSString).enumerated() {
                var block = found.block
                // A block in a row stands in from the margin as the row's words do.
                let indent = found.range.location < storage.length ? ((storage.attribute(.paragraphStyle, at: found.range.location, effectiveRange: nil) as? NSParagraphStyle)?.headIndent ?? 0) : 0
                let width = max(width - indent, 120)
                block.room = width
                block.resized = { [weak self] in self?.restyle() }
                if block.info == EditorBlock.card {
                    let row = found.lines.lowerBound
                    block.showAsLink = { [weak self] in self?.toggleCard(row: row) }
                }
                // Written in, a query shows the words it asks with, and a link's card its words: a
                // picture has none to show — it stays the picture, the caret beside it.
                let reveals = found.block.info != EditorBlock.picture
                guard !(reveals && found.lines.contains(where: revealed.contains)), let content = parent.blockView(block) else { continue }
                let key = "\(index)|\(found.block.info)|\(found.block.info == EditorBlock.picture || found.block.info == EditorBlock.card ? found.block.source : "")"
                used.insert(key)
                let host = hosts[key] ?? {
                    let host = BlockHost(in: view)
                    hosts[key] = host
                    return host
                }()
                // A picture's row, or a card's, alone: chosen whole, as a thing, and shown so.
                let row = found.lines.lowerBound
                let standsIn = (found.block.info == EditorBlock.picture || found.block.info == EditorBlock.card) && among[row] == nil && found.lines.count == 1
                var shown = AnyView(content.frame(width: width, alignment: .leading))
                if standsIn {
                    standing.insert(row)
                    #if os(macOS)
                    let choose: (() -> Void)? = { [weak self] in self?.view?.chooseStandIn(row) }
                    #else
                    let choose: (() -> Void)? = nil
                    #endif
                    shown = AnyView(ChosenBlock(choice: blockChoice, row: row, choose: choose, content: shown))
                }
                let height = host.show(shown, width: width)
                if let written = among[found.lines.lowerBound], found.range.length > 0 {
                    // The line's words stay as they are; what writes its pictures is
                    // not shown, and the room they take is left under the line.
                    for range in written where NSMaxRange(range) <= storage.length {
                        storage.addAttributes([.font: BodyStyler.hiddenFont, .foregroundColor: EditorColor.clear], range: range)
                    }
                    let whole = (storage.string as NSString).paragraphRange(for: NSRange(location: found.range.location, length: 0))
                    let style = ((storage.attribute(.paragraphStyle, at: found.range.location, effectiveRange: nil) as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle) ?? NSMutableParagraphStyle()
                    style.paragraphSpacing += height + 10
                    storage.addAttribute(.paragraphStyle, value: style, range: whole)
                    placed.append((host, found.range, indent))
                    continue
                }
                replaced.formUnion(found.lines)
                // The block's own lines are folded to nothing; the room it takes is left under them.
                let folded = NSMutableParagraphStyle()
                folded.maximumLineHeight = 0.5
                folded.minimumLineHeight = 0.5
                folded.lineSpacing = 0
                let last = NSMutableParagraphStyle()
                last.setParagraphStyle(folded)
                last.paragraphSpacing = height + 12
                storage.addAttributes([.font: BodyStyler.hiddenFont, .foregroundColor: EditorColor.clear, .paragraphStyle: folded], range: found.range)
                let text = storage.string as NSString
                let final = text.paragraphRange(for: NSRange(location: NSMaxRange(found.range), length: 0))
                storage.addAttribute(.paragraphStyle, value: last, range: final.length > 0 ? final : found.range)
                placed.append((host, found.range, indent))
            }
            for (key, host) in hosts where !used.contains(key) {
                host.remove()
                hosts[key] = nil
            }
            guard !placed.isEmpty else {
                view.blocksBottom = 0
                return replaced
            }
            manager.ensureLayout(for: container)
            var bottom: CGFloat = 0
            for (host, range, indent) in placed {
                let glyph = manager.glyphIndexForCharacter(at: max(NSMaxRange(range) - 1, range.location))
                let line = manager.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
                host.move(to: CGPoint(x: view.containerOrigin.x + indent, y: view.containerOrigin.y + line.maxY + 4))
                bottom = max(bottom, host.bottom)
            }
            view.blocksBottom = bottom
            return replaced
        }

        /// What is typed next takes the look of the line it is typed on.
        private func typingAttributes(_ styler: BodyStyler) -> [NSAttributedString.Key: Any] {
            guard let view, let storage = view.noteStorage else { return styler.baseAttributes }
            var attributes = styler.baseAttributes
            let caret = view.caret.location
            if let line = layout.lines.first(where: { Int($0.start) <= caret && caret <= Int($0.end) }) {
                let at = min(Int(line.start), max(storage.length - 1, 0))
                if storage.length > 0, let style = storage.attribute(.paragraphStyle, at: at, effectiveRange: nil) { attributes[.paragraphStyle] = style }
                if storage.length == Int(line.start) || line.start == line.end {
                    // An empty row has no character to carry its indentation: the caret after its mark.
                    let paragraph = NSMutableParagraphStyle()
                    paragraph.lineSpacing = BodyStyler.lineSpacing(for: line.kind, depth: line.depth, prose: parent.prose, font: parent.theme.body, theme: parent.theme)
                    paragraph.firstLineHeadIndent = BodyStyler.wordsIndent(of: line, step: parent.theme.step, prose: parent.prose, marks: parent.theme.marks)
                    paragraph.headIndent = paragraph.firstLineHeadIndent
                    if let multiple = styler.lineHeightMultiple { paragraph.lineHeightMultiple = multiple }
                    attributes[.paragraphStyle] = paragraph
                }
            } else if layout.lines.isEmpty, storage.length == 0, !parent.prose {
                // No row at all yet — a note just made: the caret waits after the bullet its first row will have (see `drawEmptyRow`).
                let paragraph = NSMutableParagraphStyle()
                paragraph.firstLineHeadIndent = parent.theme.step
                paragraph.headIndent = parent.theme.step
                attributes[.paragraphStyle] = paragraph
            }
            return attributes
        }

        private func reportHeight() {
            guard let view, view.bounds.width > 0 else { return }
            let height = view.height(forWidth: view.bounds.width)
            if abs(height - parent.height) > 0.5 {
                DispatchQueue.main.async { [weak self] in self?.parent.height = height }
            }
        }

        // What was typed is the note's to take.

        /// Takes what the view now shows that the note does not: called
        /// when the text view says its text changed.
        func typed() {
            guard !isApplying, let view, !view.isComposing else { return }
            let now = view.shownText as NSString
            let was = shown as NSString
            guard !now.isEqual(to: shown) else { return }
            // What changed in the view, as one replacement of what was shown.
            var prefix = 0
            let limit = min(now.length, was.length)
            while prefix < limit, now.character(at: prefix) == was.character(at: prefix) { prefix += 1 }
            var suffix = 0
            while suffix < limit - prefix, now.character(at: now.length - 1 - suffix) == was.character(at: was.length - 1 - suffix) { suffix += 1 }
            // Not through the middle of a pair of surrogates.
            if prefix > 0, UTF16.isLeadSurrogate(was.character(at: prefix - 1)) { prefix -= 1 }
            if suffix > 0, UTF16.isTrailSurrogate(was.character(at: was.length - suffix)) { suffix -= 1 }
            // Something put in where the same could have been put in a little earlier — a line break
            // after a line break: where the caret is says which, for it stands just after what was put in.
            let added = now.length - was.length
            let caret = view.caret.location
            if added > 0, prefix + suffix == was.length, view.caret.length == 0, caret < prefix + added, caret >= added,
               was.isEqual(to: now.replacingCharacters(in: NSRange(location: caret - added, length: added), with: "")) {
                prefix = caret - added
                suffix = was.length - prefix
            }
            let typed = now.substring(with: NSRange(location: prefix, length: now.length - prefix - suffix))
            let edit = editor.replace(start: UInt32(prefix), end: UInt32(was.length - suffix), replacement: typed)
            settle(edit, typed: true)
        }

        /// After the editor took a change: the view is made to show what
        /// the editor now does, which is usually what it already shows.
        ///
        /// `typed`: the change was the view's own. Then, where the editor
        /// made no more of it, the caret is left where the view has it —
        /// which is not always at the change's end: a word set right by
        /// the keyboard, after the space that followed it, is changed
        /// behind the caret, and the caret is not to go back to it.
        /// `reveal`: the caret scrolled into sight — not when what was done was done
        /// elsewhere, a box ticked by a click, which would carry the river to the caret.
        func settle(_ edit: BodyEdit?, typed: Bool = false, reveal: Bool = true) {
            guard let view, let storage = view.noteStorage else { return }
            let text = editor.text()
            var edit = edit
            if typed, storage.string == text { edit = nil }
            if storage.string != text {
                // The editor made more of it than was typed — `- ` became a bullet.
                isApplying = true
                let now = storage.string as NSString
                let want = text as NSString
                var prefix = 0
                let limit = min(now.length, want.length)
                while prefix < limit, now.character(at: prefix) == want.character(at: prefix) { prefix += 1 }
                var suffix = 0
                while suffix < limit - prefix, now.character(at: now.length - 1 - suffix) == want.character(at: want.length - 1 - suffix) { suffix += 1 }
                storage.replaceCharacters(in: NSRange(location: prefix, length: now.length - prefix - suffix), with: want.substring(with: NSRange(location: prefix, length: want.length - prefix - suffix)))
                isApplying = false
            }
            shown = text
            if let edit {
                isApplying = true
                let length = (text as NSString).length
                let start = min(Int(edit.selectionStart), length)
                view.caret = NSRange(location: start, length: min(Int(edit.selectionEnd), length) - start)
                isApplying = false
            }
            restyle()
            if reveal { view.scrollRangeToVisible(view.caret) }
            parent.onChange()
            tellFolds()
            updateOffers()
            #if os(iOS)
            view.noteSettled()
            #endif
        }

        // MARK: An outline's rows

        /// The row the caret is in: its place among the note's lines.
        /// `nil` for a note shown as text.
        var caretRow: Int? {
            guard let view else { return nil }
            let caret = view.caret.location
            return layout.lines.lastIndex { Int($0.start) <= caret }
        }

        /// Whether a row of the outline is a list's: one that can have rows under it.
        func isListRow(_ row: Int) -> Bool {
            guard layout.lines.indices.contains(row), case .item = layout.lines[row].kind else { return false }
            return true
        }

        /// Asks the app to show a row — the caret's, if none is said — as a
        /// note of its own: in this card, or (`apart`) in one of its own.
        /// The row is given a name for it, if it had none, which is a
        /// change to the note. Says whether it was asked: not for a row
        /// that is no list's, nor of an app that shows no such thing.
        @discardableResult
        func zoom(row: Int? = nil, apart: Bool) -> Bool {
            guard let ask = parent.onZoom, let view, !view.isComposing, let row = row ?? caretRow, let name = editor.rowName(row: UInt32(row)) else { return false }
            parent.onChange()
            ask(name, apart)
            return true
        }

        /// Rows of the outline as they are written: their bullets and boxes with them.
        func markdown(ofRows rows: [Int]) -> String? {
            guard !rows.isEmpty else { return nil }
            let written = editor.markdownOf(rows: rows.map { UInt32($0) })
            return written.isEmpty ? nil : written
        }

        /// Carries out a command on some rows of an outline — lines of
        /// the note, counted from the first — wherever the caret is, which
        /// stays with its words. Says whether there was anything to do.
        @discardableResult
        func perform(_ command: EditCommand, onRows rows: [Int]) -> Bool {
            guard let view, !view.isComposing, !rows.isEmpty else { return false }
            let kept = view.caret
            guard let edit = editor.performOn(rows: rows.map { UInt32($0) }, selectionStart: UInt32(kept.location), selectionEnd: UInt32(NSMaxRange(kept)), command: command) else { return false }
            settle(edit)
            return true
        }

        /// Puts rows before another, at a depth: where they were carried
        /// to. Says whether that moved them.
        @discardableResult
        func moveRows(_ rows: [Int], before: Int, depth: Int) -> Bool {
            guard let view, !view.isComposing, !rows.isEmpty else { return false }
            let kept = view.caret
            guard let edit = editor.moveRows(rows: rows.map { UInt32($0) }, before: UInt32(before), depth: UInt32(depth), selectionStart: UInt32(kept.location), selectionEnd: UInt32(NSMaxRange(kept))) else { return false }
            settle(edit)
            return true
        }

        /// Of a row of an outline that is a link alone — and so can be shown
        /// as the link's card — whether it is shown so; nil for any other row.
        func linkRowIsCard(_ row: Int) -> Bool? {
            guard layout.lines.indices.contains(row) else { return nil }
            let line = layout.lines[row]
            guard let written = editor.rowMarkdown(row: UInt32(row)), EditorBlock.cardLink(written) != nil else { return nil }
            return line.isCard
        }

        /// A row shown as its link's card, or as its words again. Says whether it changed.
        @discardableResult
        func toggleCard(row: Int) -> Bool {
            perform(.toggleCard, onRows: [row])
        }

        /// Writes other words in place of some of the note's: a link's, renamed.
        func rewrite(_ range: NSRange, as words: String) {
            guard let view, !view.isComposing, NSMaxRange(range) <= (shown as NSString).length else { return }
            settle(editor.replace(start: UInt32(range.location), end: UInt32(NSMaxRange(range)), replacement: words))
        }

        /// Puts rows written as Markdown — carried here from another note —
        /// before a row, at a depth. Says whether there was anything to put.
        @discardableResult
        func insertRows(_ markdown: String, before: Int, depth: Int) -> Bool {
            guard let view, !view.isComposing else { return false }
            let kept = view.caret
            guard let edit = editor.insertRows(markdown: markdown, before: UInt32(before), depth: UInt32(depth), selectionStart: UInt32(kept.location), selectionEnd: UInt32(NSMaxRange(kept))) else { return false }
            settle(edit)
            return true
        }

        /// Hands some rows to the app to put in another note; taken out
        /// of this one when the app says it has them — if they are still
        /// as they were handed over.
        func moveElsewhere(_ rows: [Int]) {
            guard let move = parent.onMoveRows, !rows.isEmpty else { return }
            let markdown = editor.markdownOf(rows: rows.map { UInt32($0) })
            guard !markdown.isEmpty else { return }
            move(markdown) { [weak self] in
                guard let self, self.editor.markdownOf(rows: rows.map { UInt32($0) }) == markdown else { return }
                self.perform(.deleteRows, onRows: rows)
            }
        }

        // MARK: Pictures, and an address, pasted

        /// Has the app keep pictures pasted or dropped, and writes them
        /// where the caret is — or at a place: where they were let go.
        /// Says whether the app took them.
        @discardableResult
        func insert(pictures: [EditorPastedPicture], at place: Int? = nil, asLine: Bool = false) -> Bool {
            guard let view, !view.isComposing, !pictures.isEmpty else { return false }
            let paths = parent.savePictures(pictures)
            guard !paths.isEmpty else { return false }
            // A file says its name, which the one it is kept by is made from; a picture has none to say.
            let names = pictures.count == paths.count ? pictures.map { EditorFiles.isKept($0.fileExtension) ? $0.name ?? "" : "" } : paths.map { _ in "" }
            var written = zip(paths, names).map { "![\($1.filter { !"[]\n".contains($0) })](\($0))" }.joined(separator: " ")
            let range = place.map { NSRange(location: $0, length: 0) } ?? view.caret
            // A line of its own: after the words of the caret's line, if it has any.
            if asLine {
                let text = shown as NSString
                let line = text.lineRange(for: NSRange(location: min(range.location, text.length), length: 0))
                let words = text.substring(with: line).trimmingCharacters(in: .whitespacesAndNewlines)
                if !words.isEmpty {
                    var end = NSMaxRange(line)
                    if end > line.location, text.character(at: end - 1) == 10 { end -= 1 }
                    written = "\n" + written
                    settle(editor.replace(start: UInt32(end), end: UInt32(end), replacement: written))
                    return true
                }
            }
            settle(editor.replace(start: UInt32(range.location), end: UInt32(NSMaxRange(range)), replacement: written))
            return true
        }

        /// Words pasted over what is selected, or at the caret: the engine
        /// makes of them the rows and paragraphs they are. Says whether it did.
        func paste(_ words: String) -> Bool {
            guard let view, !view.isComposing, !words.isEmpty else { return false }
            settle(editor.paste(start: UInt32(view.caret.location), end: UInt32(NSMaxRange(view.caret)), text: words))
            return true
        }

        /// An address pasted onto the words selected: they link to it.
        /// Says whether it was an address, and words to link.
        func link(to pasted: String) -> Bool {
            guard let view, !view.isComposing, view.caret.length > 0, let address = webAddress(text: pasted) else { return false }
            let selection = view.caret
            guard let edit = editor.link(selectionStart: UInt32(selection.location), selectionEnd: UInt32(NSMaxRange(selection)), address: address) else { return false }
            settle(edit)
            return true
        }

        // MARK: A link being typed, and the pages offered for it

        private(set) var offering: (found: BodyCompletion, offers: [EditorOffer], chosen: Int)?
        #if os(macOS)
        /// The list under the caret: a window of its own.
        var offerList: OfferList?
        #endif
        /// Where a link was being typed when its list was put away: not
        /// offered for again until another is begun.
        private var putAway: UInt32?

        var isOffering: Bool { offering != nil }

        /// Looks at what is being typed at the caret, and lists what the app offers for it.
        func updateOffers() {
            guard let view, view.isWriting, view.caret.length == 0, !view.isComposing,
                  let found = completionAt(body: view.shownText, caret: UInt32(view.caret.location)), found.kind != .tag
            else {
                putAway = nil
                return hideOffers()
            }
            guard putAway != found.start else { return hideOffers() }
            let offers = found.kind == .command ? Self.commandOffers(found.typed) : Array(parent.offers(found).prefix(8))
            guard !offers.isEmpty else { return hideOffers() }
            // The same one stays chosen while the list is the same.
            let chosen = offering.flatMap { was in was.offers == offers ? was.chosen : nil } ?? 0
            offering = (found, offers, chosen)
            showOffers()
        }

        func hideOffers() {
            offering = nil
            closeOffers()
        }

        func moveOffer(by step: Int) {
            guard var now = offering, view?.window != nil else { return }
            now.chosen = (now.chosen + step + now.offers.count) % now.offers.count
            offering = now
            showOffers()
        }

        /// Takes the offer at a place in the list: the one clicked, or tapped.
        func acceptOffer(at index: Int) {
            offering?.chosen = index
            acceptOffer()
        }

        /// Writes the link to the page chosen, in place of what was typed. Says whether there was one.
        @discardableResult
        func acceptOffer() -> Bool {
            guard let now = offering, now.offers.indices.contains(now.chosen) else { return false }
            hideOffers()
            // A command: what was typed for it goes, and it is done to the row.
            if now.found.kind == .command {
                guard let chosen = Self.commands.first(where: { $0.id == now.offers[now.chosen].name }) else { return false }
                // The space it was typed after goes with it, where nothing follows but the line's end or another space.
                let shown = editor.text() as NSString
                var start = Int(now.found.start)
                let end = Int(now.found.end)
                let after = end < shown.length ? shown.character(at: end) : 10
                if start > 0, shown.character(at: start - 1) == 32, after == 10 || after == 32 { start -= 1 }
                settle(editor.replace(start: UInt32(start), end: now.found.end, replacement: ""))
                perform(chosen.command)
                return true
            }
            let link = (now.found.kind == .embed ? "![[" : "[[") + now.offers[now.chosen].name + "]]"
            settle(editor.replace(start: now.found.start, end: now.found.end, replacement: link))
            return true
        }

        /// What `/` offers, by name: the row made another kind, and what is
        /// done to a row most — a way to each without its keys.
        static let commands: [(id: String, title: String, keys: String, symbol: String, words: String, command: EditCommand)] = [
            ("checkbox", "Checkbox", "⇧⌘L", "checkmark.square", "checkbox checklist todo to-do box", .turnCheckbox),
            ("bullet", "Bullet", "⇧⌘8", "list.bullet", "bullet list", .turnBullet),
            ("numbered", "Numbered", "", "list.number", "numbered number ordered list", .turnNumbered),
            ("heading1", "Heading 1", "", "textformat.size.larger", "heading 1 h1 title", .turnHeading1),
            ("heading2", "Heading 2", "", "textformat.size", "heading 2 h2", .turnHeading2),
            ("heading3", "Heading 3", "", "textformat.size.smaller", "heading 3 h3", .turnHeading3),
            ("quote", "Quote", "", "text.quote", "quote blockquote", .turnQuote),
            ("text", "Plain Text", "", "text.alignleft", "plain text paragraph body", .turnParagraph),
            ("duplicate", "Duplicate Row", "⌃⌘D", "plus.square.on.square", "duplicate copy row", .duplicateRows),
            ("top", "Move to Top", "", "arrow.up.to.line", "move top row", .moveToTop),
            ("bottom", "Move to Bottom", "", "arrow.down.to.line", "move bottom row", .moveToBottom),
            ("delete", "Delete Row", "⇧⌘K", "trash", "delete remove row", .deleteRows),
        ]

        /// The commands named by what was typed after `/`: each word the start of a word of one's name.
        static func commandOffers(_ typed: String) -> [EditorOffer] {
            let asked = typed.lowercased().split(separator: " ")
            return commands.filter { command in
                let words = (command.title.lowercased() + " " + command.words).split(separator: " ")
                return asked.allSatisfy { word in words.contains { $0.hasPrefix(word) } }
            }
            .map { EditorOffer(name: $0.id, title: $0.title, detail: $0.keys.isEmpty ? nil : $0.keys, symbol: $0.symbol) }
        }

        /// Puts the list away, until another link is begun.
        func dismissOffers() {
            putAway = offering?.found.start
            hideOffers()
        }

        /// The caret moved: the lines whose markup shows are those it is in.
        func selectionChanged() {
            guard !isApplying, let view, view.isWriting else { return }
            if BodyStyler.revealed(layout, selection: view.caret) != revealed { restyle() } else { placeTitleChip() }
            // The caret gone elsewhere: what was being typed there is no longer being typed.
            if isOffering { updateOffers() }
        }

        func focusChanged(_ focused: Bool) {
            if !focused { hideOffers() }
            restyle()
            parent.onFocus(focused)
        }

        /// Carries out one of the editor's commands. Says whether it had
        /// anything to do.
        @discardableResult
        func perform(_ command: EditCommand, at place: Int? = nil) -> Bool {
            guard let view, !view.isComposing else { return false }
            let selection = place.map { NSRange(location: $0, length: 0) } ?? view.caret
            guard var edit = editor.perform(selectionStart: UInt32(selection.location), selectionEnd: UInt32(NSMaxRange(selection)), command: command) else { return false }
            if place != nil {
                // Done elsewhere than at the caret: the caret stays where it was.
                let kept = view.caret
                edit.selectionStart = UInt32(kept.location)
                edit.selectionEnd = UInt32(NSMaxRange(kept))
            }
            settle(edit, reveal: place == nil)
            return true
        }

        func undo() {
            if let edit = editor.undo() { settle(edit) }
        }

        func redo() {
            if let edit = editor.redo() { settle(edit) }
        }
    }
}

/// Which row standing in for a picture or a card is chosen: watched by
/// what is drawn in their places.
@Observable
final class BlockChoice {
    var row: Int?
    /// How many times the block chosen has been asked to be looked at.
    var asked = 0
}

/// What is drawn in a row's place, told whether that row is chosen, and
/// how to choose it.
struct ChosenBlock: View {
    let choice: BlockChoice
    let row: Int
    let choose: (() -> Void)?
    let content: AnyView

    var body: some View {
        content
            .environment(\.editorBlockChosen, choice.row == row)
            .environment(\.chooseEditorBlock, choose)
            .environment(\.editorBlockAsked, choice.asked)
    }
}

extension NoteEditor {
    /// What each link to a page is shown as: a river's name, what the app calls the page, or as it is written.
    func labels(_ label: (String) -> String?) -> [String: String] {
        Dictionary(linkTargets().map { ($0, riverName(linkTarget: $0) ?? label($0) ?? $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// The note's text as a view of it shows it, its links by what the app calls
    /// their pages: the same before the note has been shown as after, so that a
    /// place found in it is that place once it is.
    public func shownText(linkLabel: (String) -> String?) -> String {
        setLinkLabels(labels: labels(linkLabel))
        return text()
    }
}
