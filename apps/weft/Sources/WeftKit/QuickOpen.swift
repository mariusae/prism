#if os(macOS)
import Prism
import PrismEmblem
import SwiftUI

/// ⌘K: find a page, or name a new one — the one place everything is gone
/// to from, and every command done from. With nothing typed: today, what
/// is pinned and in the inbox, what was written last. Typed: the pages of
/// that name, the pages saying it, and a new page so named; `#tag` the
/// pages of a tag; `is:task` what is to do; `>` the commands of the menus.
/// Beside the list, the note chosen, to be read before it is gone to.
struct QuickOpen: View {
    let store: GraphStore
    @Binding var isShown: Bool
    /// What was typed to bring it up, if a key brought it up.
    var seed: String = ""
    /// Whether only the river shown is looked in: its notes, by name and by what they say.
    @State private var typed = ""
    @State private var sections: [Section] = []
    @State private var chosen = 0
    /// The note chosen, as it reads: beside the list.
    @State private var preview: (path: String, text: String)?
    @FocusState private var focused: Bool
    /// Where the pointer lay when the list was last drawn or arrowed through: until it moves from there, it chooses nothing.
    @State private var still = NSEvent.mouseLocation

    private var rows: [Row] { sections.flatMap(\.rows) }
    /// What the list needs: it is as tall as what it holds, to a limit.
    private var listHeight: CGFloat {
        let rows = sections.flatMap(\.rows)
        let tall = rows.reduce(CGFloat(0)) { $0 + ($1.snippet == nil ? 34 : 58) }
        return 16 + tall + CGFloat(sections.filter { $0.title != nil }.count) * 28 + (rows.isEmpty ? 46 : 0)
    }
    private var isBrowsing: Bool { typed.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "magnifyingglass").font(.system(size: 17, weight: .medium)).foregroundStyle(Color.inkSecondary)
                TextField("Find a note, or name a new one", text: $typed)
                    .textFieldStyle(.plain)
                    .font(.system(size: 20))
                    .foregroundStyle(Color.inkText)
                    .focused($focused)
                    // ⌘↩: to the note where it is already open, not opened anew.
                    .onKeyPress(.return, phases: .down) { press in
                        guard press.modifiers.contains(.command) else { return .ignored }
                        go(toOpen: true)
                        return .handled
                    }
                    .onSubmit { go() }
                    .onKeyPress(.downArrow) { move(1) }
                    .onKeyPress(.upArrow) { move(-1) }
                    .onKeyPress(.escape) {
                        isShown = false
                        return .handled
                    }
            }
            .padding(.horizontal, 20)
            .frame(height: 56)
            Rectangle().fill(Color.inkRule).frame(height: 1)
            HStack(alignment: .top, spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    // Not lazy: a few dozen rows at most, and a lazy stack keeps a row it has
                    // drawn as it was while the row's place in the list stays the same.
                    VStack(alignment: .leading, spacing: 0) {
                        // Each row is known by its place in the list — never by what it is of, which two rows may share.
                        ForEach(Array(sections.enumerated()), id: \.offset) { at, section in
                            let start = sections[..<at].reduce(0) { $0 + $1.rows.count }
                            if let title = section.title {
                                Text(title.uppercased()).font(.system(size: 10.5, weight: .semibold)).kerning(0.6).foregroundStyle(Color.inkFaint)
                                    .padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 4)
                            }
                            ForEach(Array(section.rows.enumerated()), id: \.offset) { offset, row in rowView(row, at: start + offset).id(start + offset) }
                        }
                        if rows.isEmpty {
                            Text(isBrowsing ? "Nothing here yet" : "Nothing found").font(.callout).foregroundStyle(Color.inkFaint).padding(14)
                        }
                    }
                    .padding(8)
                }
                .frame(height: boxHeight)
                .onChange(of: chosen) { _, index in
                    if rows.indices.contains(index) { proxy.scrollTo(index) }
                    showPreview()
                }
            }
            .frame(width: showsPreview ? 400 : nil)
            if showsPreview {
                Rectangle().fill(Color.inkRule).frame(width: 1)
                previewView
            }
            }
            // As tall as the list, no taller: the box never runs down the window.
            .frame(height: boxHeight)
        }
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.inkPaper))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.inkRule))
        .shadow(color: .black.opacity(0.20), radius: 24, y: 10)
        .frame(maxWidth: showsPreview ? 900 : 620)
        .padding(.horizontal, 24)
        .onAppear {
            focused = true
            still = NSEvent.mouseLocation
            find()
            // What was typed to bring it up goes in once the field has the
            // caret, so that the next key adds to it rather than replaces it.
            if !seed.isEmpty { DispatchQueue.main.async { typed = seed } }
        }
        .onChange(of: typed) { _, _ in find() }
        .onChange(of: store.indexRevision) { _, _ in find() }
    }

    /// How tall the list and the note beside it stand.
    private var boxHeight: CGFloat { min(max(listHeight, showsPreview ? 300 : 0), 440) }

    /// Whether a note is shown beside the list: not when looking in the river, nor among commands.
    private var showsPreview: Bool { !typed.hasPrefix(">") }

    /// The note chosen, as it reads, quietly: its first lines, set in as its outline is.
    private var previewView: some View {
        ScrollView {
            if let preview {
                VStack(alignment: .leading, spacing: 8) {
                    Text(store.title(of: preview.path))
                        .font(.system(size: 17, weight: .semibold)).foregroundStyle(Color.inkText)
                    Text(preview.text.isEmpty ? "Nothing written yet" : preview.text)
                        .font(.system(size: 13)).foregroundStyle(preview.text.isEmpty ? Color.inkFaint : Color.inkSecondary)
                        .lineSpacing(3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(18)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: boxHeight)
    }

    private func showPreview() {
        guard showsPreview, rows.indices.contains(chosen), let path = rows[chosen].path else {
            preview = nil
            return
        }
        if preview?.path == path { return }
        let file = (try? store.engine.read(path: path)) ?? nil
        var text = Self.plain(file ?? "")
        // Its title is said above it: not again as its first line.
        let title = store.title(of: path)
        if let first = text.split(separator: "\n", maxSplits: 1).first, !title.isEmpty, first.trimmingCharacters(in: .whitespaces) == title {
            text = String(text.dropFirst(first.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        preview = (path, text)
    }

    /// A note's first lines as plain words, each set in as deep as it stands.
    static func plain(_ file: String) -> String {
        var lines = file.components(separatedBy: "\n")[...]
        if lines.first == "---", let end = lines.dropFirst().firstIndex(of: "---") { lines = lines[(end + 1)...] }
        return lines.prefix(60).map { line in
            let depth = line.prefix { $0 == " " || $0 == "\t" }.count / 2
            let words = line.replacingOccurrences(of: #"^\s*(#{1,6}\s+|[-*+]\s+(\[.\]\s+)?|\d+[.)]\s+|>\s?)"#, with: "", options: .regularExpression)
            return String(repeating: "    ", count: depth) + Self.unescaped(inlinePlainText(text: words))
        }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Characters a file keeps escaped — `&#32;` for a space kept at a line's end — as they read.
    static func unescaped(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var out = text
        for (named, said) in [("&amp;", "&"), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&nbsp;", " ")] { out = out.replacingOccurrences(of: named, with: said) }
        while let range = out.range(of: #"&#(x[0-9A-Fa-f]+|[0-9]+);"#, options: .regularExpression) {
            let code = out[range].dropFirst(2).dropLast()
            let value = code.hasPrefix("x") ? UInt32(code.dropFirst(), radix: 16) : UInt32(code)
            out.replaceSubrange(range, with: value.flatMap(UnicodeScalar.init).map { String(Character($0)) } ?? "")
        }
        return out
    }

    private func rowView(_ row: Row, at index: Int) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            EmblemView(row.emblem ?? Emblem(symbol: row.symbol), size: 20, style: row.emblem == nil ? .plain : .tile, quiet: Color.inkSecondary)
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 5 }
            VStack(alignment: .leading, spacing: 2) {
                Text(row.emblem?.caption(row.name) ?? row.name).font(.system(size: 14.5)).foregroundStyle(Color.inkText).lineLimit(1)
                if let snippet = row.snippet {
                    Text(snippet).font(.system(size: 12)).foregroundStyle(Color.inkSecondary).lineLimit(2)
                }
            }
            Spacer(minLength: 12)
            Text(row.detail).font(.system(size: 12)).foregroundStyle(Color.inkFaint)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, row.snippet == nil ? 0 : 6)
        .frame(minHeight: 34)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(index == chosen ? Color.inkHover : .clear))
        .contentShape(Rectangle())
        // The pointer chooses a row by moving onto it — not by lying where the list
        // happens to be drawn, or where it scrolls to under the arrow keys.
        .onHover { if $0, NSEvent.mouseLocation != still { chosen = index } }
        .onTapGesture {
            chosen = index
            go(toOpen: NSEvent.modifierFlags.contains(.command))
        }
    }

    private func move(_ step: Int) -> KeyPress.Result {
        guard !rows.isEmpty else { return .ignored }
        still = NSEvent.mouseLocation
        chosen = (chosen + step + rows.count) % rows.count
        return .handled
    }

    private func go(toOpen: Bool = false) {
        let rows = rows
        guard rows.indices.contains(chosen) else { return }
        isShown = false
        let row = rows[chosen]
        withAnimation(.snappy(duration: 0.28)) { (toOpen ? row.goTo ?? row.open : row.open)(store) }
    }

    // MARK: What it finds

    typealias Row = Finder.Row
    typealias Section = Finder.Section

    /// Finds again — and, where that finds the same rows (the graph moved, and nothing here did), leaves the row chosen chosen.
    private func find() {
        let before = rows.map(\.id)
        let kept = chosen
        search()
        if rows.map(\.id) == before { chosen = min(kept, max(rows.count - 1, 0)) }
        still = NSEvent.mouseLocation
    }

    private func search() {
        let name = typed.trimmingCharacters(in: .whitespaces)
        sections = name.hasPrefix(">") ? commands(String(name.dropFirst()).trimmingCharacters(in: .whitespaces)) : Finder(store: store).sections(for: name)
        chosen = 0
        showPreview()
    }

    // MARK: Commands

    /// `>`: every command of the menus that can be done now, by its name, with its key.
    private func commands(_ typed: String) -> [Section] {
        guard let bar = NSApp.mainMenu else { return [] }
        var rows: [Row] = []
        func walk(_ menu: NSMenu, in place: String?) {
            menu.update()
            for item in menu.items where !item.isSeparatorItem && !item.isHidden {
                if let submenu = item.submenu {
                    // The app's own menu and Services are not commands for here.
                    if submenu === NSApp.servicesMenu { continue }
                    walk(submenu, in: menu === bar ? (item === bar.items.first ? nil : item.title) : place)
                    continue
                }
                guard place != nil, item.isEnabled, item.action != nil, !item.title.isEmpty, Finder.names(item.title, typed) else { continue }
                rows.append(Row(id: "command:\(place ?? ""):\(item.title)", symbol: "command", name: item.title, detail: Self.keys(of: item).map { "\(place ?? "")  \($0)" } ?? (place ?? "")) { _ in
                    // Done once the palette is gone: what it does may open something of its own.
                    DispatchQueue.main.async {
                        guard let menu = item.menu else { return }
                        let index = menu.index(of: item)
                        if index >= 0 { menu.performActionForItem(at: index) }
                    }
                })
            }
        }
        walk(bar, in: nil)
        return rows.isEmpty ? [] : [Section(id: "commands", title: nil, rows: Array(rows.prefix(80)))]
    }

    /// What a menu item's key is, as a menu shows it: ⇧⌘N.
    private static func keys(of item: NSMenuItem) -> String? {
        guard !item.keyEquivalent.isEmpty else { return nil }
        let flags = item.keyEquivalentModifierMask
        var said = ""
        if flags.contains(.control) { said += "⌃" }
        if flags.contains(.option) { said += "⌥" }
        if flags.contains(.shift) || item.keyEquivalent != item.keyEquivalent.lowercased() { said += "⇧" }
        if flags.contains(.command) { said += "⌘" }
        let key: String = switch item.keyEquivalent {
        case "\r": "↩"
        case "\u{8}", "\u{7f}": "⌫"
        case "\t": "⇥"
        case " ": "Space"
        case String(UnicodeScalar(NSUpArrowFunctionKey)!): "↑"
        case String(UnicodeScalar(NSDownArrowFunctionKey)!): "↓"
        case String(UnicodeScalar(NSLeftArrowFunctionKey)!): "←"
        case String(UnicodeScalar(NSRightArrowFunctionKey)!): "→"
        default: item.keyEquivalent.uppercased()
        }
        return said + key
    }

}
#endif
