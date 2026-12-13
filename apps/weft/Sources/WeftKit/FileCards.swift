import PrismEditor
import QuickLookThumbnailing
import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
import QuickLookUI
#endif

extension EditorPicture {
    /// Whether it is a file shown as a card — a document, slides, a sheet, a
    /// book, something to hear or watch — not a picture, nor a PDF, whose pages are.
    var isFile: Bool { !address.contains("://") && EditorFiles.isKept((address as NSString).pathExtension) }

    /// What a file is called: as it was when it was put in the note, or as it is kept.
    var fileName: String {
        if !alt.isEmpty { return alt }
        let last = (address as NSString).lastPathComponent
        return last.removingPercentEncoding ?? last
    }
}

/// A line of a note with files on it: a card for each, one under another, then its pictures.
struct FileLine: View {
    let store: GraphStore
    let files: [EditorPicture]
    var room: CGFloat
    var look: (EditorPicture) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(files.enumerated()), id: \.offset) { _, file in FileCard(store: store, file: file, look: { look(file) }) }
        }
        .frame(width: min(max(room, 40), 460), alignment: .leading)
    }
}

/// A file in a note: its first page, small, its name, what it is and how
/// large. Clicked, its row is chosen, and clicked twice it is looked at;
/// on the phone, tapped.
struct FileCard: View {
    let store: GraphStore
    let file: EditorPicture
    var look: () -> Void
    @State private var thumbnail: PlatformImage?
    @Environment(\.editorBlockChosen) private var isChosen
    @Environment(\.chooseEditorBlock) private var choose

    var body: some View {
        let place = Pictures.file(at: file.address, in: store)
        HStack(spacing: 12) {
            ZStack {
                if let thumbnail {
                    Image(platform: thumbnail).resizable().aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 3, style: .continuous).strokeBorder(Color.inkRule, lineWidth: 0.5))
                } else {
                    Image(systemName: symbol).font(.system(size: 22)).foregroundStyle(Color.inkSecondary)
                }
            }
            .frame(width: 48, height: 48)
            VStack(alignment: .leading, spacing: 2) {
                Text(file.fileName).foregroundStyle(Color.inkText).lineLimit(1).truncationMode(.middle)
                Text(place.map(about) ?? "Not here yet").font(.caption).foregroundStyle(Color.inkSecondary).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .frame(height: 64)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.inkHover))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(isChosen ? Color.inkAccent : Color.inkRule, lineWidth: isChosen ? 2.5 : 0.5))
        .contentShape(Rectangle())
        #if os(macOS)
        .onTapGesture { choose?() }
        .simultaneousGesture(TapGesture(count: 2).onEnded { look() })
        .contextMenu {
            Button("Open", systemImage: "arrow.up.left.and.arrow.down.right", action: look)
            PictureFileMenu(store: store, picture: file, copies: false)
        }
        #else
        .onTapGesture(perform: look)
        .contextMenu { if let place { Button("Share\u{2026}", systemImage: "square.and.arrow.up") { PictureViewer.share(place) } } }
        #endif
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(file.fileName)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { look() }
        .task(id: place) {
            guard let place else { return thumbnail = nil }
            let request = QLThumbnailGenerator.Request(fileAt: place, size: CGSize(width: 48, height: 48), scale: 2, representationTypes: .thumbnail)
            let made = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request)
            #if os(macOS)
            thumbnail = made?.nsImage
            #else
            thumbnail = made?.uiImage
            #endif
        }
    }

    private var type: UTType? { UTType(filenameExtension: (file.address as NSString).pathExtension) }

    private var symbol: String {
        guard let type else { return "doc" }
        if type.conforms(to: .audio) { return "waveform" }
        if type.conforms(to: .movie) { return "film" }
        if type.conforms(to: .spreadsheet) { return "tablecells" }
        if type.conforms(to: .presentation) { return "rectangle.on.rectangle" }
        if type.conforms(to: .epub) { return "book.closed" }
        return "doc.text"
    }

    /// What it is, as one says it: the system's name for a Word document is a line long.
    private var kind: String {
        let ending = (file.address as NSString).pathExtension.lowercased()
        switch ending {
        case "doc", "docx": return "Word document"
        case "ppt", "pptx": return "PowerPoint slides"
        case "xls", "xlsx": return "Excel sheet"
        case "pages": return "Pages document"
        case "key": return "Keynote slides"
        case "numbers": return "Numbers sheet"
        case "rtf", "odt": return "Document"
        case "odp": return "Slides"
        case "ods": return "Sheet"
        case "epub": return "Book"
        default: return type?.conforms(to: .audio) == true ? "Audio" : type?.conforms(to: .movie) == true ? "Video" : ending.uppercased()
        }
    }

    private func about(_ place: URL) -> String {
        let size = (try? place.resourceValues(forKeys: [.fileSizeKey]))?.fileSize.map { Int64($0).formatted(.byteCount(style: .file)) }
        return [kind, size].compactMap(\.self).joined(separator: " · ")
    }
}

#if os(macOS)
/// A file looked at over the river, or beside it, as the Finder shows it.
@MainActor
final class FileModel: ViewerHearing {
    let store: GraphStore
    let viewing: Viewing
    let file: EditorPicture
    let view: QLPreviewView = QLPreviewView(frame: .zero, style: .normal)
    private var isClosed = false

    init(store: GraphStore, viewing: Viewing, file: EditorPicture) {
        (self.store, self.viewing, self.file) = (store, viewing, file)
        // Closed by `retire`, not whenever it is moved from over the river to beside it.
        view.shouldCloseWithWindow = false
        view.autostarts = false
        view.previewItem = Pictures.file(at: file.address, in: store) as NSURL?
        ViewerKeys.add(self)
    }

    var keyWindow: NSWindow? { isClosed ? nil : view.window }

    func retire() {
        guard !isClosed else { return }
        isClosed = true
        view.close()
    }

    func close() {
        withAnimation(.easeOut(duration: 0.14)) { if store.viewing?.id == viewing.id { store.viewing = nil } }
    }

    func pressed(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        switch (flags, event.charactersIgnoringModifiers ?? "") {
        case ([.command], "w"), ([], "\u{1B}"), ([], " "): close(); return true
        // Not left for the menu, where it deletes the note under this.
        default: return flags == .command && event.keyCode == 51
        }
    }
}

struct FilePanel: View {
    let store: GraphStore
    let viewing: Viewing
    let file: EditorPicture
    @State private var model: FileModel?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                Text(file.fileName).font(.headline).foregroundStyle(Color.inkText).lineLimit(1).truncationMode(.middle).padding(.leading, 6)
                Spacer(minLength: 12)
                Menu { PictureFileMenu(store: store, picture: file, copies: false) } label: { Image(systemName: "ellipsis").frame(width: 30, height: 28).contentShape(Rectangle()) }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                ViewerBesideButton()
                ViewerButton(symbol: "xmark", name: "Close (Esc)") { model?.close() }
            }
            .foregroundStyle(Color.inkSecondary)
            .padding(.horizontal, 14)
            .frame(height: 44)
            Color.inkRule.frame(height: 1)
            ZStack {
                if Pictures.file(at: file.address, in: store) == nil {
                    Text("This file is not here yet").foregroundStyle(Color.inkSecondary)
                } else if let model { HostedPreview(view: model.view) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear { if model == nil { model = FileModel(store: store, viewing: viewing, file: file) } }
        .onDisappear { model?.retire() }
    }
}

private struct HostedPreview: NSViewRepresentable {
    let view: NSView
    func makeNSView(context: Context) -> NSView {
        DispatchQueue.main.async { view.window?.makeFirstResponder(view) }
        return view
    }
    func updateNSView(_ view: NSView, context: Context) {}
}
#endif
