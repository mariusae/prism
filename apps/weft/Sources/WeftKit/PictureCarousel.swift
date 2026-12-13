#if os(macOS)
import AppKit
import PrismEditor
import SwiftUI

/// Several pictures on a line of a note, or a PDF's pages, shown one at a
/// time: turned by the arrows that come under the pointer or by two
/// fingers swept across it. Clicked, its row is chosen, as a picture's is;
/// clicked twice — or, chosen, with Space — it is looked at larger.
struct PictureCarousel: View {
    let store: GraphStore
    let pictures: [EditorPicture]
    var room: CGFloat
    var look: () -> Void
    @State private var isHovered = false
    @Environment(\.editorBlockChosen) private var isChosen
    @Environment(\.chooseEditorBlock) private var choose

    var body: some View {
        let slides = Slide.all(pictures, in: store)
        let shown = Carousels.shared.index(for: pictures, of: slides.count)
        // A long PDF's pages are of one size, but for a few: the first say how large it stands.
        let size = Carousels.size(slides.prefix(24).map { $0.natural(in: store) }, width: pictures.first?.width, room: room, dots: slides.count > 1)
        let frame = CGSize(width: size.width, height: size.height - (slides.count > 1 ? Carousels.dotsRoom : 0))
        VStack(spacing: 0) {
            ZStack {
                // A quiet ground, which the picture is fitted and centred over.
                Color.inkHover
                if slides.indices.contains(shown) {
                    SlideImage(store: store, slide: slides[shown], size: frame).id(slides[shown]).transition(.opacity)
                }
            }
            .frame(width: frame.width, height: frame.height)
            .overlay(alignment: .topTrailing) { if slides.count > 1 { SlideCount(count: slides.count, shown: shown) } }
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(isChosen ? Color.inkAccent : Color.inkRule, lineWidth: isChosen ? 2.5 : 0.5))
            .contentShape(Rectangle())
            .onTapGesture { choose?() }
            .simultaneousGesture(TapGesture(count: 2).onEnded { look() })
            .overlay {
                if isHovered, slides.count > 1 {
                    HStack {
                        arrow("chevron.left", "The One Before", enabled: shown > 0) { turn(-1, from: shown, of: slides.count) }
                        Spacer(minLength: 0)
                        arrow("chevron.right", "The Next", enabled: shown < slides.count - 1) { turn(1, from: shown, of: slides.count) }
                    }
                    .padding(.horizontal, 8)
                    .transition(.opacity)
                }
            }
            .background {
                // Two fingers across it turn it, and leave the card where it is.
                CarouselSweeps(enabled: slides.count > 1) { turn($0, from: Carousels.shared.index(for: pictures, of: slides.count), of: slides.count) }
            }
            .onHover { isHovered = $0 }
            .animation(.easeOut(duration: 0.12), value: isHovered)
            .contextMenu { menu(slides.indices.contains(shown) ? slides[shown] : nil) }
            if slides.count > 1 { SlideMarks(count: slides.count, shown: shown).frame(width: size.width, height: Carousels.dotsRoom) }
        }
        .frame(width: size.width, height: size.height, alignment: .top)
        .modifier(LooksWhenAsked(look: look))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(slides.first?.page == nil ? "Picture" : "Page") \(shown + 1) of \(slides.count)")
        .accessibilityAdjustableAction { turn($0 == .increment ? 1 : -1, from: shown, of: slides.count) }
        .accessibilityAction { look() }
    }

    private func arrow(_ symbol: String, _ name: String, enabled: Bool, act: @escaping () -> Void) -> some View {
        Button(action: act) {
            Image(systemName: symbol).font(.system(size: 13, weight: .bold)).foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(Circle().fill(.black.opacity(0.5)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(name)
        .opacity(enabled ? 1 : 0)
        .disabled(!enabled)
    }

    private func turn(_ step: Int, from shown: Int, of count: Int) {
        let next = min(max(shown + step, 0), count - 1)
        guard next != shown else { return }
        withAnimation(.easeInOut(duration: 0.16)) { Carousels.shared.set(next, for: pictures) }
    }

    @ViewBuilder private func menu(_ slide: Slide?) -> some View {
        Button("Open", systemImage: "arrow.up.left.and.arrow.down.right", action: look)
        if let slide { PictureFileMenu(store: store, picture: slide.picture, copies: slide.page == nil) }
    }
}

/// What can be done with a picture's file, or a PDF's.
struct PictureFileMenu: View {
    let store: GraphStore
    let picture: EditorPicture
    var copies = true

    var body: some View {
        if let file = Pictures.file(at: picture.address, in: store) {
            if copies, let image = Pictures.image(at: picture.address, in: store) {
                Button("Copy Image", systemImage: "doc.on.doc") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.writeObjects([image])
                }
            }
            Button(picture.isFile ? "Open in Its App" : "Open in Preview", systemImage: "arrow.up.forward.app") { NSWorkspace.shared.open(file) }
            Button("Show in Finder", systemImage: "folder") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
        } else if picture.address.hasPrefix("http"), let url = URL(string: picture.address) {
            Button("Open in Browser", systemImage: "safari") { NSWorkspace.shared.open(url) }
            Button("Copy Address", systemImage: "link") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(picture.address, forType: .string)
            }
        }
    }
}

/// Space, with the picture's row chosen, looks at it: as in the Finder.
struct LooksWhenAsked: ViewModifier {
    var look: () -> Void
    @Environment(\.editorBlockChosen) private var isChosen
    @Environment(\.editorBlockAsked) private var asked

    func body(content: Content) -> some View {
        content.onChange(of: asked) { _, _ in if isChosen { look() } }
    }
}

/// Two fingers swept across a carousel: one turn to a sweep, as soon as it has gone far enough.
private struct CarouselSweeps: View {
    var enabled: Bool
    var turn: (Int) -> Void
    @State private var turned = false

    var body: some View {
        SweepCatcher(enabled: enabled, isInner: true) { x, _ in
            guard !turned, abs(x) > 36 else { return }
            turned = true
            turn(x < 0 ? 1 : -1)
        } ended: { _ in turned = false } close: {}
    }
}
#endif
