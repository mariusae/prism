#if os(macOS)
import AppKit
import PDFKit
import PrismEditor
import SwiftUI

/// Pictures, or a PDF, looked at over the river.
struct ViewerPanel: View {
    let store: GraphStore
    let viewing: Viewing
    /// Made once, when it is first in the window: not each time the river's side is drawn.
    @State private var model: ViewerModel?

    var body: some View {
        ZStack {
            Color.inkPage.ignoresSafeArea()
            if let model { ViewerPages(store: store, model: model) }
        }
        .onAppear { if model == nil { model = ViewerModel(viewing: viewing, store: store) } }
        .onDisappear { model?.close() }
    }
}

private struct ViewerPages: View {
    let store: GraphStore
    @Bindable var model: ViewerModel
    @FocusState private var findFocused: Bool
    @AppStorage("Viewer.hidesPages") private var hidesPages = false

    var body: some View {
        VStack(spacing: 0) {
            bar
            Color.inkRule.frame(height: 1)
            HStack(spacing: 0) {
                if model.count > 1, !hidesPages {
                    Hosted(view: model.thumbnails).frame(width: 118)
                    Color.inkRule.frame(width: 1)
                }
                ZStack {
                    Hosted(view: model.view).opacity(model.state == .ready ? 1 : 0)
                    switch model.state {
                    case .loading: ProgressView().controlSize(.small)
                    case .failed: failed
                    case .ready: EmptyView()
                    }
                }
            }
        }
        .foregroundStyle(Color.inkText)
        .task { await model.load() }
        .onChange(of: model.isFinding) { _, finding in findFocused = finding }
    }

    private var failed: some View {
        ContentUnavailableView {
            Label("Couldn\u{2019}t Open It Here", systemImage: "doc.questionmark")
        } description: {
            Text(model.viewing.pictures.first?.address ?? "").lineLimit(2)
        } actions: {
            if let address = model.viewing.pictures.first?.address, address.hasPrefix("http"), let url = URL(string: address) {
                Button("Open in Browser") { NSWorkspace.shared.open(url) }
            }
        }
    }

    private var bar: some View {
        HStack(spacing: 4) {
            if model.count > 1 { button("sidebar.squares.leading", hidesPages ? "Show Pages" : "Hide Pages") { hidesPages.toggle() } }
            Text(model.viewing.title).font(.headline).foregroundStyle(Color.inkText).lineLimit(1).truncationMode(.middle).padding(.leading, 6)
            if model.count > 1 {
                Text("\(model.page + 1) of \(model.count)").font(.callout.monospacedDigit()).foregroundStyle(Color.inkSecondary).fixedSize().padding(.leading, 6)
            }
            Spacer(minLength: 12)
            if model.state == .ready {
                if model.isPaper {
                    if model.isFinding { finding } else { button("magnifyingglass", "Find (⌘F)") { model.isFinding = true } }
                    button("highlighter", "Highlight into “\(model.viewing.title)” (⌃⌘H)") { model.highlight() }.disabled(!model.hasSelection)
                }
                if model.count > 1 {
                    button(model.scrolls ? "rectangle.portrait.arrowtriangle.2.outward" : "rectangle.split.1x2", model.scrolls ? "Show One at a Time" : "Scroll Through Them") { model.toggleScrolls() }
                }
                button("minus.magnifyingglass", "Smaller (⌘−)") { model.zoom(by: 0.8) }
                button("plus.magnifyingglass", "Larger (⌘+)") { model.zoom(by: 1.25) }
            }
            if let picture = model.picture {
                Menu { PictureFileMenu(store: store, picture: picture, copies: !Papers.isPaper(picture.address)) } label: { Image(systemName: "ellipsis").frame(width: 30, height: 28).contentShape(Rectangle()) }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            }
            button("xmark", "Close (Esc)") { model.close() }
        }
        .foregroundStyle(Color.inkSecondary)
        .padding(.horizontal, 14)
        .frame(height: 44)
    }

    private var finding: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").font(.caption)
            TextField("Find", text: $model.typed).textFieldStyle(.plain).frame(width: 150).focused($findFocused).foregroundStyle(Color.inkText)
                .onSubmit { model.step(back: NSEvent.modifierFlags.contains(.shift)); findFocused = true }
            if model.typed.count > 1 { Text(model.found.isEmpty ? "None" : "\(model.foundAt + 1) of \(model.found.count)").font(.caption.monospacedDigit()).fixedSize() }
            Button { model.stopFinding() } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Color.inkFaint) }.buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .frame(height: 28)
        .background(Capsule().fill(Color.inkHover))
    }

    private func button(_ symbol: String, _ name: String, act: @escaping () -> Void) -> some View {
        Button(action: act) { Image(systemName: symbol).frame(width: 30, height: 28).contentShape(Rectangle()) }
            .buttonStyle(.plain)
            .help(name)
            .accessibilityLabel(name)
    }
}

/// A view kept elsewhere, shown here.
private struct Hosted: NSViewRepresentable {
    let view: NSView
    func makeNSView(context: Context) -> NSView { view }
    func updateNSView(_ view: NSView, context: Context) {}
}
#endif
