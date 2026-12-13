import PDFKit
import PrismEditor
import SwiftUI

/// One thing a line of pictures shows: a picture, or a page of a PDF —
/// which is written as a picture is, `![](assets/paper.pdf)`, and shown as
/// its pages, one after another among whatever else is on the line.
struct Slide: Hashable {
    var picture: EditorPicture
    /// The page, counted from none; `nil` for a picture.
    var page: Int?

    /// What a line of pictures shows, in order.
    @MainActor static func all(_ pictures: [EditorPicture], in store: GraphStore) -> [Slide] {
        pictures.flatMap { picture -> [Slide] in
            guard Papers.isPaper(picture.address), let pages = Papers.document(at: picture.address, in: store)?.pageCount, pages > 0 else { return [Slide(picture: picture)] }
            return (0..<pages).map { Slide(picture: picture, page: $0) }
        }
    }

    /// Its own size: the file's, or the page's; for one on the web, what was written, or a guess.
    @MainActor func natural(in store: GraphStore) -> CGSize {
        if let page, let paper = Papers.document(at: picture.address, in: store)?.page(at: page) { return Papers.size(of: paper) }
        if let image = Pictures.image(at: picture.address, in: store), image.size.width > 0 { return image.size }
        return CGSize(width: picture.width ?? 320, height: picture.height ?? ((picture.width ?? 320) * 0.75))
    }
}

/// The graph's PDFs: each opened once, and its pages drawn once at a size.
@MainActor
enum Papers {
    private static let opened = NSCache<NSString, PDFDocument>()
    private static let drawn: NSCache<NSString, PlatformImage> = {
        let cache = NSCache<NSString, PlatformImage>()
        cache.countLimit = 80
        return cache
    }()

    /// The largest file kept in a graph: GitHub, where graphs are kept, takes none past 100 MB.
    nonisolated static let largest = EditorFiles.largest

    nonisolated static func isPaper(_ address: String) -> Bool { address.lowercased().hasSuffix(".pdf") }

    /// A PDF in the graph, by its path there; `nil` when there is none, or it is on the web.
    static func document(at address: String, in store: GraphStore) -> PDFDocument? {
        guard let file = Pictures.file(at: address, in: store) else { return nil }
        if let known = opened.object(forKey: file.path as NSString) { return known }
        guard let document = PDFDocument(url: file) else { return nil }
        opened.setObject(document, forKey: file.path as NSString)
        return document
    }

    /// A page's size as it is read: turned, if it is turned.
    nonisolated static func size(of page: PDFPage) -> CGSize {
        let size = page.bounds(for: .cropBox).size
        return page.rotation % 180 == 0 ? size : CGSize(width: size.height, height: size.width)
    }

    /// A page drawn to fit a size, at two dots to the point.
    static func image(page index: Int, of address: String, fitting size: CGSize, in store: GraphStore) -> PlatformImage? {
        let key = "\(store.root.path)|\(address)|\(index)|\(Int(size.width))x\(Int(size.height))" as NSString
        if let known = drawn.object(forKey: key) { return known }
        guard let page = document(at: address, in: store)?.page(at: index) else { return nil }
        let image = page.thumbnail(of: CGSize(width: size.width * 2, height: size.height * 2), for: .cropBox)
        drawn.setObject(image, forKey: key)
        return image
    }
}

extension Pictures {
    /// Where a picture or a PDF is kept, if it is a file in the graph.
    static func file(at address: String, in store: GraphStore) -> URL? {
        guard !address.contains("://"), let place = try? store.engine.absolutePath(path: address.removingPercentEncoding ?? address),
              FileManager.default.fileExists(atPath: place) else { return nil }
        return URL(fileURLWithPath: place)
    }
}

/// A slide drawn to fit the room it is given.
struct SlideImage: View {
    let store: GraphStore
    let slide: Slide
    let size: CGSize

    var body: some View {
        if let page = slide.page {
            if let image = Papers.image(page: page, of: slide.picture.address, fitting: size, in: store) {
                Image(platform: image).resizable().aspectRatio(contentMode: .fit)
            }
        } else if let image = Pictures.image(at: slide.picture.address, in: store), image.size.width > 0 {
            Image(platform: image).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
        } else if slide.picture.address.hasPrefix("http"), let url = URL(string: slide.picture.address) {
            AsyncImage(url: url) { image in image.resizable().aspectRatio(contentMode: .fit) } placeholder: { Color.clear }
        } else {
            // No such file, or not one that can be read: said, rather than left blank.
            Label(slide.picture.address, systemImage: Papers.isPaper(slide.picture.address) ? "doc.richtext" : "photo")
                .font(.caption).foregroundStyle(Color.inkSecondary).lineLimit(1).padding(8)
        }
    }
}

/// Which slide each line of pictures shows, by its first picture's
/// address: kept as how this device shows the notes. Turned in the note or
/// in the viewer, it is turned in both.
@MainActor
@Observable
final class Carousels {
    static let shared = Carousels()
    private static let key = "Carousels"
    private var shown = UserDefaults.standard.dictionary(forKey: key) as? [String: Int] ?? [:]

    func index(for pictures: [EditorPicture], of count: Int) -> Int {
        min(max(pictures.first.flatMap { shown[$0.address] } ?? 0, 0), max(count - 1, 0))
    }

    func set(_ index: Int, for pictures: [EditorPicture]) {
        guard let first = pictures.first, shown[first.address] != index else { return }
        shown[first.address] = index
        UserDefaults.standard.set(shown, forKey: Self.key)
    }

    /// No picture stands taller than this in a note.
    #if os(macOS)
    nonisolated static let maxHeight: CGFloat = 520
    #else
    nonisolated static let maxHeight: CGFloat = 420
    #endif
    /// Under a carousel's pictures: a dot for each.
    nonisolated static let dotsRoom: CGFloat = 20

    /// A picture's size where there is so much room across: no wider than
    /// the room, no taller than `maxHeight`, its shape kept.
    nonisolated static func fitted(_ natural: CGSize, width: CGFloat) -> CGSize {
        guard natural.width > 0, natural.height > 0 else { return .zero }
        var width = width
        var height = width * natural.height / natural.width
        if height > maxHeight {
            height = maxHeight
            width = height * natural.width / natural.height
        }
        return CGSize(width: floor(width), height: floor(height))
    }

    /// A carousel's size: as wide as there is room — or as its first
    /// picture was given to be — and as tall as the tallest of its
    /// pictures there, its dots under them. On the Mac, where a card is
    /// wider than a page is, no wider than the widest of them, and none
    /// drawn larger than it is.
    nonisolated static func size(_ naturals: [CGSize], width: CGFloat?, room: CGFloat, dots: Bool = true) -> CGSize {
        let width = min(width ?? room, max(room, 40))
        #if os(macOS)
        let sizes = naturals.map { fitted($0, width: min(width, $0.width)) }
        let across = max(sizes.map(\.width).max() ?? 0, min(160, width))
        #else
        let sizes = naturals.map { fitted($0, width: width) }
        let across = width
        #endif
        return CGSize(width: floor(across), height: floor(max(sizes.map(\.height).max() ?? 0, 30)) + (dots ? dotsRoom : 0))
    }
}

/// Under a carousel: a dot for each slide, the one shown dark — or, with
/// more than there is room to count, a short track and where in it one is.
struct SlideMarks: View {
    let count: Int
    let shown: Int

    var body: some View {
        if count <= 12 {
            HStack(spacing: 6) {
                ForEach(0..<count, id: \.self) { one in Circle().fill(one == shown ? Color.inkText : Color.inkFaint).frame(width: 6, height: 6) }
            }
        } else {
            let track: CGFloat = 96, thumb = max(track / CGFloat(count), 14)
            Capsule().fill(Color.inkRule).frame(width: track, height: 4)
                .overlay(alignment: .leading) {
                    Capsule().fill(Color.inkText).frame(width: thumb, height: 4).offset(x: (track - thumb) * CGFloat(shown) / CGFloat(max(count - 1, 1)))
                }
        }
    }
}

/// "3/8", in a picture's corner.
struct SlideCount: View {
    let count: Int
    let shown: Int

    var body: some View {
        Text("\(shown + 1)/\(count)")
            .font(.system(size: 12, weight: .semibold).monospacedDigit())
            .foregroundStyle(.white)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(.black.opacity(0.45)))
            .padding(10)
    }
}
