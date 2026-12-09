import AppKit

/// A window drawn into a picture without being shown: what checks compare.
@MainActor
enum Snapshot {
    static func take(_ window: MainWindow, to url: URL) {
        guard let view = window.window?.contentView else { return }
        view.layoutSubtreeIfNeeded()
        guard let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: image)
        try? image.representation(using: .png, properties: [:])?.write(to: url)
    }
}
