#if os(iOS)
import PDFKit
import PrismEditor
import SwiftUI
import UIKit

/// A PDF — with the pictures on its line, if there are any — read over
/// the app, at the page the note was turned to: scrolled, pinched, found
/// in, and its words highlighted into the note.
struct PhoneViewer: View {
    let store: GraphStore
    let viewing: Viewing
    @State private var model: ViewerModel?

    var body: some View {
        ZStack {
            Color.inkPage.ignoresSafeArea()
            if let model { PhoneViewerPages(store: store, model: model) }
        }
        .foregroundStyle(Color.inkText)
        .onAppear { if model == nil { model = ViewerModel(viewing: viewing, store: store) } }
        .onDisappear { model?.close() }
    }
}

private struct PhoneViewerPages: View {
    let store: GraphStore
    @Bindable var model: ViewerModel
    @FocusState private var findFocused: Bool
    @State private var showsPages = false

    var body: some View {
        VStack(spacing: 0) {
            if model.isFinding { finding } else { bar }
            Color.inkRule.frame(height: 1)
            PaperPages(model: model).ignoresSafeArea(edges: .bottom)
        }
        .onChange(of: model.isFinding) { _, finding in findFocused = finding }
        .sheet(isPresented: $showsPages) { PageGrid(model: model).presentationDetents([.medium, .large]) }
    }

    private var bar: some View {
        HStack(spacing: 14) {
            button("xmark", "Close") { model.close() }
            Button { showsPages = true } label: {
                VStack(alignment: .leading, spacing: 1) {
                    Text(model.viewing.title).font(.callout.weight(.semibold)).foregroundStyle(Color.inkText).lineLimit(1)
                    if model.count > 1 { Text("\(model.page + 1) of \(model.count)").font(.caption.monospacedDigit()).foregroundStyle(Color.inkSecondary) }
                }
                .contentShape(Rectangle())
            }
            .disabled(model.count < 2)
            .accessibilityHint("Shows every page")
            Spacer(minLength: 4)
            if model.state == .ready {
                button("magnifyingglass", "Find") { model.isFinding = true }
                button("highlighter", "Highlight the words chosen, into \u{201C}\(model.viewing.title)\u{201D}") { highlight() }.disabled(!model.hasSelection)
            }
            if model.canKeep { button("square.and.arrow.down", "Keep in \u{201C}\(model.viewing.title)\u{201D}") { model.keep() }.disabled(model.isKeeping) }
            if let picture = model.picture, let file = Pictures.file(at: picture.address, in: store) {
                button("square.and.arrow.up", "Share") { PictureViewer.share(file) }
            }
        }
        .font(.system(size: 17))
        .buttonStyle(.plain)
        .foregroundStyle(Color.inkAccent)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var finding: some View {
        HStack(spacing: 12) {
            TextField("Find", text: $model.typed).focused($findFocused).submitLabel(.next).autocorrectionDisabled().textInputAutocapitalization(.never)
                .onSubmit { model.step(back: false); findFocused = true }
                .padding(.horizontal, 12).padding(.vertical, 7)
                .background(Capsule().fill(Color.inkHover))
            if model.typed.count > 1 { Text(model.found.isEmpty ? "None" : "\(model.foundAt + 1) of \(model.found.count)").font(.caption.monospacedDigit()).foregroundStyle(Color.inkSecondary).fixedSize() }
            button("chevron.up", "The One Before") { model.step(back: true) }.disabled(model.found.isEmpty)
            button("chevron.down", "The Next") { model.step(back: false) }.disabled(model.found.isEmpty)
            Button("Done") { model.stopFinding() }.font(.callout.weight(.semibold))
        }
        .font(.system(size: 17))
        .tint(Color.inkAccent)
        .foregroundStyle(Color.inkAccent)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    private func highlight() {
        model.highlight()
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    private func button(_ symbol: String, _ name: String, act: @escaping () -> Void) -> some View {
        Button(action: act) { Image(systemName: symbol).frame(minWidth: 30, minHeight: 34).contentShape(Rectangle()) }.accessibilityLabel(name)
    }
}

/// A PDF's pages, in whatever shows them — the viewer, or the reader —
/// and what is said until they are there.
struct PaperPages: View {
    let model: ViewerModel

    var body: some View {
        ZStack {
            PaperView(view: model.view).opacity(model.state == .ready ? 1 : 0)
            switch model.state {
            case .loading: ProgressView()
            case .failed: ContentUnavailableView("Couldn\u{2019}t Open It Here", systemImage: "doc.questionmark", description: Text(model.viewing.pictures.first?.address ?? "").font(.footnote))
            case .ready: EmptyView()
            }
        }
        .task(id: ObjectIdentifier(model)) { if model.state == .loading { await model.load() } }
    }
}

private struct PaperView: UIViewRepresentable {
    let view: PDFView
    func makeUIView(context: Context) -> PDFView { view }
    func updateUIView(_ view: PDFView, context: Context) {}
}

/// Every page small, to go to one.
private struct PageGrid: View {
    let model: ViewerModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 92), spacing: 14)], spacing: 14) {
                    ForEach(0..<model.count, id: \.self) { index in
                        Button { model.go(to: index); dismiss() } label: {
                            VStack(spacing: 5) {
                                PageThumbnail(page: model.view.document?.page(at: index))
                                    .frame(height: 124)
                                    .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(index == model.page ? Color.inkAccent : Color.inkRule, lineWidth: index == model.page ? 2.5 : 0.5))
                                Text("\(index + 1)").font(.caption.monospacedDigit()).foregroundStyle(index == model.page ? Color.inkAccent : Color.inkSecondary)
                            }
                        }
                        .buttonStyle(.plain)
                        .id(index)
                    }
                }
                .padding(18)
            }
            .onAppear { proxy.scrollTo(model.page, anchor: .center) }
        }
        .background(Color.inkPaper)
    }
}

private struct PageThumbnail: View {
    let page: PDFPage?
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            Color.white
            if let image { Image(uiImage: image).resizable().aspectRatio(contentMode: .fit) }
        }
        .aspectRatio(page.map { let size = Papers.size(of: $0); return size.width / max(size.height, 1) } ?? 0.77, contentMode: .fit)
        .onAppear { if image == nil { image = page?.thumbnail(of: CGSize(width: 220, height: 300), for: .cropBox) } }
    }
}
#endif
