import SwiftUI
#if os(macOS)
import AppKit
import PrismEditor
#else
import UIKit
#endif

/// The pages that link to a note, at its foot: one line of quiet text —
/// "Linked from Ada, Cosmo, and 7 more". Each name goes to where that page
/// speaks of the note; "Linked from" to a river of them all; "7 more" to
/// the rest, listed.
struct MentionLine: View {
    let titles: [String]
    /// What it opens with: "Linked from", or "Written in today".
    var label = "Linked from"
    /// Beside each name, the icon it is shown with, if any: a river's.
    var icons: [String?] = []
    var open: (Int) -> Void
    var openAll: () -> Void
    /// What a name shows of its note — under the pointer a moment, on the
    /// Mac; held, on the phone — as a link does: where it speaks of this one.
    var preview: ((Int) -> AnyView?)?
    /// Whether the excerpts are shown under the line; nil where they cannot be.
    var unfolded: Bool? = nil
    var onUnfold: () -> Void = {}
    @State private var width: CGFloat = 320
    #if os(macOS)
    @State private var hover = MentionHover()
    #endif

    private static let size: CGFloat = {
        #if os(macOS)
        12
        #else
        13
        #endif
    }()

    // On the Mac its names are links, and look it: blue, as a link in a note
    // is; and the arrow stands where the rows' bullets do, the words where
    // theirs start. On the phone the line is as narrow as it is, and quiet.
    #if os(macOS)
    @MainActor private static var arrowRoom: CGFloat { Ink.editorTheme.step }
    private static let nameInk = Color.inkAccent, labelInk = Color.inkSecondary
    /// How long a name may be, so that one note's first words do not take the line.
    private static let longest = 40
    #else
    private static let arrowRoom: CGFloat = size + 4
    private static let nameInk = Color.inkSecondary, labelInk = Color.inkFaint
    private static let longest = Int.max
    #endif

    /// A name as the line says it: whole, or cut at a word.
    static func short(_ title: String, to longest: Int = Self.longest) -> String {
        guard title.count > longest else { return title }
        let cut = title.prefix(longest)
        let words = cut.lastIndex(of: " ").map { cut[..<$0] } ?? cut
        return words.trimmingCharacters(in: CharacterSet(charactersIn: " ,.;:–—-")) + "…"
    }

    /// How wide words are in the line's face: the set's label face — what is said about a note.
    @MainActor private static func measure(_ words: String) -> CGFloat {
        let font = TextSettings.face.font(.label, size: size)
        return ceil((words as NSString).size(withAttributes: [.font: font]).width)
    }

    /// How many names fit the line whole, with room left for "and N more".
    private func fitting() -> Int {
        var used = Self.measure(label + " ") + (unfolded == nil ? 0 : Self.arrowRoom)
        for (index, title) in titles.enumerated() {
            let left = titles.count - index - 1
            let next = used + Self.measure(Self.short(title) + (left > 0 ? ", " : "")) + (icon(index) == nil ? 0 : Self.size + 3)
            let more = left > 0 ? Self.measure(" and \(left) more") : 0
            if next + more > width { return max(index, 1) }
            used = next
        }
        return titles.count
    }

    private func icon(_ index: Int) -> String? { icons.indices.contains(index) ? icons[index] : nil }

    var body: some View {
        let shown = min(fitting(), titles.count)
        HStack(spacing: 0) {
            if let unfolded {
                Button { onUnfold() } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: Self.size * 0.7, weight: .bold))
                        .rotationEffect(.degrees(unfolded ? 90 : 0))
                        .foregroundStyle(Color.inkFaint)
                        .frame(width: Self.arrowRoom, height: Self.size + 6)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                #if os(macOS)
                .help(unfolded ? "Hide Where It Is Linked From" : "Show Where It Is Linked From")
                #endif
            }
            Button { openAll() } label: { Text(label + " ").foregroundStyle(Self.labelInk) }
                .buttonStyle(.plain)
                .help("Every Mention, as a River")
            if unfolded == true {
                Text("\(titles.count)").foregroundStyle(Color.inkFaint).monospacedDigit()
            } else {
            ForEach(Array(titles.prefix(shown).enumerated()), id: \.offset) { index, title in
                let name = Button { open(index) } label: {
                    HStack(spacing: 3) {
                        if let icon = icon(index) { Image(systemName: icon).font(.system(size: Self.size * 0.85)).foregroundStyle(Color.inkFaint) }
                        Text(Self.short(title)).foregroundStyle(Self.nameInk).lineLimit(1)
                    }
                }
                    .buttonStyle(.plain)
                #if os(macOS)
                name.pointerStyle(.link)
                    .onHover { inside in
                        if inside, let card = preview?(index) { hover.enter(index, showing: card) } else { hover.leave(index) }
                    }
                    .simultaneousGesture(TapGesture().onEnded { hover.close() })
                #else
                if let shown = preview?(index) {
                    name.contextMenu {
                        Button("Open", systemImage: "arrow.up.forward") { open(index) }
                    } preview: {
                        shown.frame(width: 300)
                    }
                } else {
                    name
                }
                #endif
                if index < shown - 1 || shown < titles.count {
                    Text(index < shown - 1 ? ", " : " ").foregroundStyle(Color.inkFaint)
                }
            }
            if shown < titles.count {
                Menu {
                    ForEach(Array(titles.enumerated().dropFirst(shown)), id: \.offset) { index, title in
                        Button(title) { open(index) }
                    }
                } label: {
                    Text("and \(titles.count - shown) more").foregroundStyle(Self.nameInk).underline(color: Color.inkRule)
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                #if os(macOS)
                .menuIndicator(.hidden)
                .fixedSize()
                #endif
            }
            }
            Spacer(minLength: 0)
        }
        .font(TextSettings.font(Self.size, role: .label))
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width.rounded() } action: { width = $0 }
    }
}

#if os(macOS)
/// A name's card, by the pointer once it has rested on the name a moment —
/// as a link's in a note is — and gone once the pointer is off both.
@MainActor
final class MentionHover {
    private var on: Int?
    private var card: HoverCard?
    private var wait: Task<Void, Never>?

    func enter(_ index: Int, showing content: AnyView) {
        guard on != index else { return }
        on = index
        close()
        wait = Task { [weak self] in
            // Long enough that passing over a name shows nothing.
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled, let self, self.on == index, let window = NSApp.keyWindow ?? NSApp.mainWindow else { return }
            let card = HoverCard(content: content, at: NSEvent.mouseLocation, over: window)
            card.onLeave = { [weak self] in self?.leaveSoon() }
            self.card = card
        }
    }

    func leave(_ index: Int) {
        guard on == index else { return }
        on = nil
        leaveSoon()
    }

    /// Gone unless, a moment on, the pointer is on the card — or back on a name.
    private func leaveSoon() {
        wait?.cancel()
        guard card != nil else { return }
        wait = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, let self, let card = self.card, !card.isPointed, self.on == nil else { return }
            self.close()
        }
    }

    func close() {
        wait?.cancel()
        wait = nil
        card?.close()
        card = nil
    }
}
#endif
