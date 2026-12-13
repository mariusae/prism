#if os(macOS)
import AppKit
import Prism
import SwiftUI
import WebKit

/// A page on the web, read over the river: its words alone, set as notes
/// are, or the site itself; what is highlighted in it written into the note.
@MainActor
@Observable
final class ArticleModel: ViewerHearing {
    let store: GraphStore
    let viewing: Viewing
    let source: ReaderSource
    let web = ReaderWeb()
    var reading: Bool
    var isFinding = false
    var typed = "" { didSet { if typed != oldValue { find(back: false) } } }
    /// Whether what was typed was found, when it was last looked for.
    private(set) var wasFound = true
    @ObservationIgnored private var isClosed = false

    init(store: GraphStore, viewing: Viewing, source: ReaderSource) {
        (self.store, self.viewing, self.source) = (store, viewing, source)
        reading = ReaderPlace.reads(source.url)
        ViewerKeys.add(self)
    }

    var keyWindow: NSWindow? { isClosed ? nil : web.view.window }

    func show() {
        web.show(source, reading: reading, marks: store.highlights(in: viewing.note, of: source.address), root: store.root)
    }

    func toggleReading() {
        reading.toggle()
        ReaderPlace.setReads(reading, for: source.url)
        show()
    }

    func retire() {
        isClosed = true
        web.view.stopLoading()
        // A site left playing would go on.
        web.view.loadHTMLString("", baseURL: nil)
    }

    func close() {
        withAnimation(.easeOut(duration: 0.14)) { if store.viewing?.id == viewing.id { store.viewing = nil } }
    }

    func highlight() {
        web.highlight { [weak self] passage in
            guard let self, !passage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return NSSound.beep() }
            self.store.highlight(passage, of: self.source.address, in: self.viewing.note)
        }
    }

    func find(back: Bool) {
        guard !typed.isEmpty else { wasFound = true; return }
        let how = WKFindConfiguration()
        how.backwards = back
        how.wraps = true
        web.view.find(typed, configuration: how) { [weak self] result in MainActor.assumeIsolated { self?.wasFound = result.matchFound } }
    }

    func stopFinding() {
        isFinding = false
        typed = ""
        web.view.window?.makeFirstResponder(web.view)
    }

    func pressed(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        switch (flags, event.charactersIgnoringModifiers?.lowercased() ?? "") {
        case ([.command], "w"): close()
        case ([.command], "f"): isFinding = true
        case ([.command], "g"): find(back: false)
        case ([.command, .shift], "g"): find(back: true)
        case ([.command], "="), ([.command], "+"), ([.command, .shift], "+"), ([.command, .shift], "="): web.view.pageZoom = min(web.view.pageZoom * 1.1, 3)
        case ([.command], "-"): web.view.pageZoom = max(web.view.pageZoom / 1.1, 0.5)
        case ([.command], "0"): web.view.pageZoom = 1
        case ([.control, .command], "h"): highlight()
        case ([], "\u{1B}"): if isFinding { stopFinding() } else { close() }
        default:
            // Not left for the menu, where it deletes the note under this.
            return flags == .command && event.keyCode == 51 && !(event.window?.firstResponder is NSText)
        }
        return true
    }
}

struct ArticlePanel: View {
    let store: GraphStore
    let viewing: Viewing
    let source: ReaderSource
    let steps: ViewerSteps
    @State private var model: ArticleModel?

    var body: some View {
        ZStack { if let model { ArticlePages(model: model, steps: steps) } }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onAppear { if model == nil { model = ArticleModel(store: store, viewing: viewing, source: source) } }
            .onDisappear { model?.retire() }
    }
}

private struct ArticlePages: View {
    @Bindable var model: ArticleModel
    let steps: ViewerSteps
    @FocusState private var findFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            bar
            Color.inkRule.frame(height: 1)
            ReaderWebView(web: model.web)
                .overlay {
                    if model.web.isFetching {
                        VStack(spacing: 10) {
                            ProgressView().controlSize(.small)
                            Text("Reading the page\u{2026}").font(.footnote).foregroundStyle(Color.inkSecondary)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color.inkCard)
                    }
                }
        }
        .background(Color.inkCard)
        .foregroundStyle(Color.inkText)
        // Shown, and set again when the face or the size notes are set in changes.
        .task(id: "\(TextSettings.size) \(TextSettings.face.rawValue)") { model.show() }
        .task { model.web.view.window?.makeFirstResponder(model.web.view) }
        .onChange(of: model.isFinding) { _, finding in findFocused = finding }
    }

    private var bar: some View {
        HStack(spacing: 4) {
            VStack(alignment: .leading, spacing: 0) {
                Text(model.web.title ?? model.viewing.title).font(.headline).foregroundStyle(Color.inkText).lineLimit(1)
                Text(model.source.name).font(.caption).lineLimit(1)
            }
            .padding(.leading, 6)
            Spacer(minLength: 12)
            steps
            if model.isFinding { finding } else { ViewerButton(symbol: "magnifyingglass", name: "Find (⌘F)") { model.isFinding = true } }
            ViewerButton(symbol: "highlighter", name: "Highlight into “\(model.viewing.title)” (⌃⌘H)") { model.highlight() }
            ViewerButton(symbol: model.reading ? "doc.plaintext.fill" : "doc.plaintext", name: model.reading ? "Show the Site" : "Show Its Words Alone") { model.toggleReading() }
            ViewerButton(symbol: "safari", name: "Open in the Browser") { NSWorkspace.shared.open(model.source.url) }
            ViewerBesideButton()
            ViewerButton(symbol: "xmark", name: "Close (Esc)") { model.close() }
        }
        .foregroundStyle(Color.inkSecondary)
        .padding(.horizontal, 14)
        .frame(height: 44)
        .background(Color.inkPage)
    }

    private var finding: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").font(.caption)
            TextField("Find", text: $model.typed).textFieldStyle(.plain).frame(width: 150).focused($findFocused).foregroundStyle(Color.inkText)
                .onSubmit { model.find(back: NSEvent.modifierFlags.contains(.shift)); findFocused = true }
            if !model.wasFound { Text("None").font(.caption) }
            Button { model.stopFinding() } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Color.inkFaint) }.buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .frame(height: 28)
        .background(Capsule().fill(Color.inkHover))
    }
}
#endif
