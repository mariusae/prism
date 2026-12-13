#if os(iOS)
import PrismEditor
import QuickLook
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The pictures a line of a note is: one, as wide as it was given, or as
/// it is, or as there is room for, and no taller than `maxHeight`; or
/// several written side by side, or a PDF's pages, shown one at a time — a carousel, turned
/// by a tap at either edge or a swipe, a dot for each under it. Tapped, a
/// picture is looked at over the app; held, it can be copied or shared.
struct PhonePictures: View {
    let store: GraphStore
    let pictures: [EditorPicture]
    var room: CGFloat
    /// The note they are in, by its path: where what is highlighted in a PDF goes.
    var note: String?
    var title: String

    init(store: GraphStore, pictures: [EditorPicture], room: CGFloat, note: String? = nil, title: String = "") {
        self.store = store
        self.pictures = pictures
        self.room = room
        self.note = note
        self.title = title
    }

    var body: some View {
        let files = pictures.filter(\.isFile)
        if !files.isEmpty {
            let rest = pictures.filter { !$0.isFile }
            VStack(alignment: .leading, spacing: 6) {
                FileLine(store: store, files: files, room: room) { file in
                    guard let place = self.file(file) else { return }
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    PictureViewer.show([place], at: 0)
                }
                if !rest.isEmpty { PhonePictures(store: store, pictures: rest, room: room, note: note, title: title) }
            }
        } else if pictures.count > 1 || pictures.first.map({ Papers.isPaper($0.address) }) == true { carousel } else if let picture = pictures.first { single(picture) }
    }

    private func image(_ picture: EditorPicture) -> UIImage? {
        guard let image = Pictures.image(at: picture.address, in: store), image.size.width > 0 else { return nil }
        return image
    }

    /// A picture's own size: a file's; for one on the web, what was written, or a guess.
    private func natural(_ picture: EditorPicture) -> CGSize {
        if let image = image(picture) { return image.size }
        return CGSize(width: picture.width ?? 320, height: picture.height ?? ((picture.width ?? 320) * 0.75))
    }

    private func isRemote(_ picture: EditorPicture) -> Bool { picture.address.hasPrefix("http://") || picture.address.hasPrefix("https://") }

    /// Where a picture is kept, if it is a file in the graph: the engine says.
    private func file(_ picture: EditorPicture) -> URL? {
        guard !picture.address.contains("://") else { return nil }
        let path = picture.address.removingPercentEncoding ?? picture.address
        guard let place = try? store.engine.absolutePath(path: path), FileManager.default.fileExists(atPath: place) else { return nil }
        return URL(fileURLWithPath: place)
    }

    // MARK: One

    @ViewBuilder private func single(_ picture: EditorPicture) -> some View {
        if let image = image(picture) {
            let size = Carousels.fitted(image.size, width: min(picture.width ?? image.size.width, max(room, 40)))
            framed(Image(uiImage: image).resizable().frame(width: size.width, height: size.height))
                .contentShape(Rectangle())
                .onTapGesture { look(at: picture) }
                .contextMenu { held(picture) }
        } else if isRemote(picture), let url = URL(string: picture.address) {
            let size = Carousels.fitted(natural(picture), width: min(picture.width ?? 320, max(room, 40)))
            framed(AsyncImage(url: url) { image in image.resizable().aspectRatio(contentMode: .fit) } placeholder: { Color.inkHover }
                .frame(width: size.width, height: size.height))
        } else {
            Label(picture.address, systemImage: "photo").font(.caption).foregroundStyle(Color.inkSecondary).lineLimit(1)
                .padding(8).frame(height: 30).background(RoundedRectangle(cornerRadius: 5).fill(Color.inkHover))
        }
    }

    private func framed<Content: View>(_ content: Content) -> some View {
        content
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.inkRule, lineWidth: 1))
    }

    // MARK: Several

    private var carousel: some View {
        let slides = Slide.all(pictures, in: store)
        // A long PDF's pages are of one size, but for a few: the first say how large it stands.
        let size = Carousels.size(slides.prefix(24).map { $0.natural(in: store) }, width: pictures.first?.width, room: room, dots: slides.count > 1)
        let frame = CGSize(width: size.width, height: size.height - (slides.count > 1 ? Carousels.dotsRoom : 0))
        let shown = Carousels.shared.index(for: pictures, of: slides.count)
        let picture = slides[shown].picture
        return VStack(spacing: 0) {
            ZStack {
                // A quiet ground, which the picture is fitted and centred over.
                Color.inkHover
                SlideImage(store: store, slide: slides[shown], size: frame).id(slides[shown]).transition(.opacity)
            }
            .frame(width: frame.width, height: frame.height)
            // Which, of how many, at the top right.
            .overlay(alignment: .topTrailing) { if slides.count > 1 { SlideCount(count: slides.count, shown: shown) } }
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.inkRule, lineWidth: 1))
            .contentShape(Rectangle())
            // Its edges turn it; anywhere else, its pictures are looked at.
            .gesture(SpatialTapGesture().onEnded { tap in
                let edge = slides.count > 1 ? size.width * 0.3 : 0
                if tap.location.x < edge { turn(-1, from: shown, of: slides.count) }
                else if tap.location.x > size.width - edge { turn(1, from: shown, of: slides.count) }
                else { look(at: picture) }
            })
            .gesture(CarouselSwipe { turn($0, from: shown, of: slides.count) })
            .contextMenu { held(picture) }
            if slides.count > 1 { SlideMarks(count: slides.count, shown: shown).frame(width: size.width, height: Carousels.dotsRoom) }
        }
        .frame(width: size.width, height: size.height, alignment: .top)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(slides[shown].page == nil ? "Picture" : "Page") \(shown + 1) of \(slides.count)")
        .accessibilityAdjustableAction { direction in turn(direction == .increment ? 1 : -1, from: shown, of: slides.count) }
    }

    /// To the picture so many after the one shown — before, for fewer than
    /// none — faded across. At either end, it goes no further, and says so.
    private func turn(_ step: Int, from shown: Int, of count: Int) {
        let next = min(max(shown + step, 0), count - 1)
        guard next != shown else {
            UIImpactFeedbackGenerator(style: .rigid).impactOccurred(intensity: 0.5)
            return
        }
        withAnimation(.easeInOut(duration: 0.2)) { Carousels.shared.set(next, for: pictures) }
        UISelectionFeedbackGenerator().selectionChanged()
    }

    // MARK: Looked at, copied, shared

    /// The pictures over the app, in Quick Look, from one of them: to zoom into and share.
    /// With a PDF among them, in the app's own viewer, where its words can be highlighted.
    private func look(at picture: EditorPicture) {
        if let note, pictures.contains(where: { Papers.isPaper($0.address) }) {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            return store.look(at: pictures, in: note, title: title)
        }
        let kept = pictures.filter { file($0) != nil }
        guard !kept.isEmpty else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        PictureViewer.show(kept.compactMap(file), at: kept.firstIndex(of: picture) ?? 0)
    }

    @ViewBuilder private func held(_ picture: EditorPicture) -> some View {
        if let file = file(picture) {
            Button("Copy", systemImage: "doc.on.doc") {
                guard let data = try? Data(contentsOf: file) else { return }
                UIPasteboard.general.setItems([[(UTType(filenameExtension: file.pathExtension) ?? .image).identifier: data]])
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            }
            Button("Share\u{2026}", systemImage: "square.and.arrow.up") { PictureViewer.share(file) }
        }
    }
}

/// A swipe across a carousel: left for the next picture, right for the one
/// before. A pan that begins only when it goes sideways, so that the river
/// still scrolls under a finger that goes down it; and one a card's own
/// sideways pan waits on, so that the swipe turns the carousel and does
/// not push the card aside.
struct CarouselSwipe: UIGestureRecognizerRepresentable {
    var turned: (Int) -> Void

    /// What a card's swipe knows a carousel's by.
    final class Pan: UIPanGestureRecognizer {}

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer else { return false }
            let velocity = pan.velocity(in: pan.view)
            return abs(velocity.x) > abs(velocity.y) * 1.4
        }

        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            !(other is UIPanGestureRecognizer)
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> Pan {
        let pan = Pan()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        return pan
    }

    func handleUIGestureRecognizerAction(_ recognizer: Pan, context: Context) {
        guard recognizer.state == .ended else { return }
        let moved = recognizer.translation(in: recognizer.view).x, velocity = recognizer.velocity(in: recognizer.view).x
        if moved < -24 || velocity < -300 { turned(1) } else if moved > 24 || velocity > 300 { turned(-1) }
    }
}

/// Pictures looked at over the app, in Quick Look; and one shared.
@MainActor
final class PictureViewer: NSObject, QLPreviewControllerDataSource, QLPreviewControllerDelegate {
    /// Kept while it shows them: the viewer holds its source loosely.
    private static var showing: PictureViewer?
    private let files: [URL]

    private init(files: [URL]) { self.files = files }

    static func show(_ files: [URL], at index: Int) {
        guard !files.isEmpty, let presenter = top else { return }
        let viewer = PictureViewer(files: files)
        showing = viewer
        let preview = QLPreviewController()
        preview.dataSource = viewer
        preview.delegate = viewer
        preview.currentPreviewItemIndex = min(max(index, 0), files.count - 1)
        presenter.present(preview, animated: true)
    }

    static func share(_ file: URL) {
        guard let presenter = top else { return }
        let share = UIActivityViewController(activityItems: [file], applicationActivities: nil)
        share.popoverPresentationController?.sourceView = presenter.view
        share.popoverPresentationController?.sourceRect = CGRect(x: presenter.view.bounds.midX, y: presenter.view.bounds.midY, width: 0, height: 0)
        presenter.present(share, animated: true)
    }

    /// What is in front, to present over.
    private static var top: UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let window = scenes.first { $0.activationState == .foregroundActive }?.keyWindow ?? scenes.first?.keyWindow
        var presenter = window?.rootViewController
        while let next = presenter?.presentedViewController { presenter = next }
        return presenter
    }

    nonisolated func numberOfPreviewItems(in controller: QLPreviewController) -> Int {
        MainActor.assumeIsolated { files.count }
    }

    nonisolated func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem {
        MainActor.assumeIsolated { files[index] as NSURL }
    }

    nonisolated func previewControllerDidDismiss(_ controller: QLPreviewController) {
        MainActor.assumeIsolated { Self.showing = nil }
    }
}

#if DEBUG
/// A carousel on its own, to try it out before the editor hands one over:
/// `-PictureHarness "![](assets/a.png) ![](assets/b.png)"`. It stands in
/// a card that swipes aside, in a river that scrolls, as it will in a note.
struct PictureHarness: View {
    let store: GraphStore
    let line: String
    /// With `-PictureHarnessSave`: what keeping a picture in the graph said.
    @State private var saved: [String] = []

    static var line: String? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let flag = arguments.firstIndex(of: "-PictureHarness"), arguments.indices.contains(flag + 1) else { return nil }
        return arguments[flag + 1]
    }

    var body: some View {
        GeometryReader { space in
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    ForEach(0..<3, id: \.self) { card in
                        VStack(alignment: .leading, spacing: 14) {
                            Text(card == 0 ? "Pictures on a line" : "A card to scroll by").font(.system(size: 22, weight: .semibold))
                            if card == 0, let pictures = PictureLine(line: line) {
                                PhonePictures(store: store, pictures: pictures.pictures, room: space.size.width - 20 - 32)
                            } else {
                                Text(card == 0 ? "Not a line of pictures: \(line)" : String(repeating: "Words to make the card tall. ", count: 30))
                            }
                            if card == 0 { ForEach(saved, id: \.self) { Text($0).font(.caption.monospaced()) } }
                        }
                        .padding(16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: Measures.cardRadius, style: .continuous).fill(Color.inkCard))
                        .modifier(CardSwipe(leading: [SwipeAction(name: "Inbox", symbol: "tray.and.arrow.down", tint: .blue) {}], trailing: [SwipeAction(name: "Close", symbol: "xmark", tint: .gray) {}], enabled: true))
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 12)
            }
        }
        .background(Color.inkPage.ignoresSafeArea())
        .foregroundStyle(Color.inkText)
        .task {
            // The first picture kept again: as a png, its bytes its own; as any other kind, a JPEG.
            guard ProcessInfo.processInfo.arguments.contains("-PictureHarnessSave"), saved.isEmpty,
                  let first = PictureLine(line: line)?.pictures.first, let place = try? store.engine.absolutePath(path: first.address),
                  let data = FileManager.default.contents(atPath: place) else { return }
            for kind in ["png", "heic"] {
                let path = store.savePicture(data: data, fileExtension: kind)
                let kept = path.flatMap { try? store.engine.absolutePath(path: $0) }.flatMap { FileManager.default.contents(atPath: $0) }
                saved.append("\(kind) → \(path ?? "nil") \(kept?.count ?? 0) bytes\(kept == data ? ", the same" : "") \(kept.map { $0.prefix(3) == Data([0xFF, 0xD8, 0xFF]) ? "JPEG" : "" } ?? "")")
            }
        }
    }
}
#endif
#endif
