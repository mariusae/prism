import Foundation
import PDFKit
import Prism
import Vision

/// Reads the words in the graph's pictures — a screenshot's, a receipt's,
/// a whiteboard's — and tells them to the engine, which finds pages by
/// them as by their own words. The engine says which pictures are still
/// to be read, and keeps what each said; all that is done here is the
/// reading, which is the device's (Vision's) to do.
///
/// A few at a time, in the background, at no one's expense: whenever the
/// graph has changed, until none is left. A picture is read once. A PDF
/// is one of them: it says its words itself, but for one that was scanned.
enum PictureWords {
    /// The words Vision reads in a picture, a line to a line. Nothing,
    /// for a picture without any, or a file that is no picture.
    static func read(_ url: URL) -> String {
        if Papers.isPaper(url.path) { return read(paper: url) }
        return read(VNImageRequestHandler(url: url, options: [:]))
    }

    private static func read(_ picture: VNImageRequestHandler) -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        guard (try? picture.perform([request])) != nil else { return "" }
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }

    /// A PDF's words, page after page. A page with none is a picture of
    /// one, and read as one — the first few: each takes a moment.
    private static func read(paper url: URL) -> String {
        guard let document = PDFDocument(url: url) else { return "" }
        var said: [String] = [], scanned = 0
        for index in 0..<document.pageCount {
            autoreleasepool {
                guard let page = document.page(at: index) else { return }
                if let words = page.string, words.contains(where: { $0.isLetter }) { return said.append(words) }
                guard scanned < 60 else { return }
                scanned += 1
                let size = Papers.size(of: page), scale = min(2, 2400 / max(size.width, size.height, 1))
                let image = page.thumbnail(of: CGSize(width: size.width * scale, height: size.height * scale), for: .cropBox)
                #if os(macOS)
                let picture = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
                #else
                let picture = image.cgImage
                #endif
                if let picture { said.append(read(VNImageRequestHandler(cgImage: picture, options: [:]))) }
            }
        }
        return said.joined(separator: "\n")
    }

    /// Reads every picture the engine has yet to hear of. Answers how many it read.
    static func readAll(engine: PrismEngine, root: URL) async -> Int {
        var count = 0
        while !Task.isCancelled, let unread = try? engine.picturesUnread(limit: 8), !unread.isEmpty {
            for asset in unread {
                if Task.isCancelled { return count }
                let url = root.appendingPathComponent(asset)
                // Not there yet — still on its way in: left for the next time round.
                guard FileManager.default.fileExists(atPath: url.path) else { continue }
                try? engine.setPictureWords(asset: asset, words: read(url))
                count += 1
                await Task.yield()
            }
            // Only files that are not there are left: nothing more to do for now.
            if unread.allSatisfy({ !FileManager.default.fileExists(atPath: root.appendingPathComponent($0).path) }) { break }
        }
        return count
    }
}
