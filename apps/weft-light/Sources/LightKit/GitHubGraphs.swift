import Foundation
import Prism

/// Graphs kept on GitHub: those the GitHub App may reach, brought down to
/// this Mac; and a folder here put up on a new repository.
public enum GitHubGraphs {
    /// Where a repository's graph is kept on this Mac: Weft Light's own, beside no other app's.
    public static func folder(for fullName: String) -> URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent("Weft Light/Graphs", isDirectory: true)
            .appendingPathComponent(fullName.replacingOccurrences(of: "/", with: "--"), isDirectory: true)
    }

    public static func isOnThisMac(_ fullName: String) -> Bool {
        FileManager.default.fileExists(atPath: folder(for: fullName).appendingPathComponent(".git").path)
    }

    private final class Watcher: CloneWatcher, @unchecked Sendable {
        let heard: @Sendable (CloneProgress) -> Void
        init(heard: @escaping @Sendable (CloneProgress) -> Void) { self.heard = heard }
        func onProgress(progress: CloneProgress) { heard(progress) }
    }

    /// Brings a repository's graph down into `folder` — whole, or not at
    /// all: what came down of a clone cut short is cleared away. Off the main thread.
    public static func clone(_ url: String, into folder: URL, token: TokenProvider?, progress: @escaping @Sendable (CloneProgress) -> Void = { _ in }) async throws {
        try await Task.detached(priority: .userInitiated) {
            if FileManager.default.fileExists(atPath: folder.appendingPathComponent(".git").path) { return }
            let partial = folder.deletingLastPathComponent().appendingPathComponent(".\(folder.lastPathComponent).partial")
            try? FileManager.default.removeItem(at: partial)
            try FileManager.default.createDirectory(at: folder.deletingLastPathComponent(), withIntermediateDirectories: true)
            do {
                // The engine that clones is let go; the graph opens its own.
                _ = try PrismEngine.cloneRepository(url: url, root: partial.path, options: Graph.options, token: token, watcher: Watcher(heard: progress))
                try FileManager.default.moveItem(at: partial, to: folder)
            } catch {
                try? FileManager.default.removeItem(at: partial)
                throw error
            }
        }.value
    }

    /// Gives a graph with no remote one: `origin` at `url`. Its history
    /// goes up at the next sync. The graph must be closed first.
    public static func connect(_ root: URL, to url: String) async throws {
        try await Task.detached {
            _ = try PrismEngine.create(root: root.path, remoteUrl: url, options: Graph.options, token: nil)
        }.value
    }

    /// What a clone's progress says, in words.
    public static func says(_ progress: CloneProgress?) -> String {
        guard let progress else { return "Reaching GitHub…" }
        switch progress.part {
        case .receiving:
            let size = ByteCountFormatter.string(fromByteCount: Int64(progress.bytes), countStyle: .file)
            return "Receiving \(progress.done.formatted()) of \(progress.total.formatted()) objects, \(size)"
        case .resolving: return "Putting the history together…"
        case .checkingOut:
            return progress.done >= progress.total ? "Reading your notes…" : "Writing out \(progress.done.formatted()) of \(progress.total.formatted()) files"
        }
    }
}

public extension Account {
    /// The repositories the GitHub App was let into. Off the main thread.
    func repositories() async throws -> [GitHubRepository] {
        guard let github else { return [] }
        return try await Task.detached { try github.repositories() }.value
    }

    /// A new repository of the person's own, private unless asked otherwise.
    func createRepository(_ name: String, isPrivate: Bool = true) async throws -> GitHubRepository {
        guard let github else { throw NotSignedIn() }
        return try await Task.detached { try github.createRepository(name: name, isPrivate: isPrivate) }.value
    }

    /// The page where the GitHub App is let into repositories.
    var installURL: URL? { Setup.appSlug.isEmpty ? nil : URL(string: githubInstallUrl(appSlug: Setup.appSlug)) }

    struct NotSignedIn: LocalizedError {
        public var errorDescription: String? { "Not signed in to GitHub." }
    }
}
