import AppKit
import LightKit
import Prism
import SwiftUI

/// Notes kept on GitHub: signing in, the repositories to open a graph
/// from, and putting the folder open now up on a new repository.
@MainActor
final class GitHubWindow: NSWindowController, NSWindowDelegate {
    /// What the window was asked to do: open a graph, or connect the one open.
    struct Asks {
        var open: (URL) -> Void
        var useFolder: () -> Void
        /// The folder open now, if it has no remote: what can be put up.
        var unconnected: URL?
        var connect: (GitHubRepository) async throws -> Void
        var signedInOrOut: () -> Void
    }

    init(asks: Asks) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 460), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Notes on GitHub"
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        window.contentView = NSHostingView(rootView: GitHubView(asks: asks, close: { [weak self] in self?.close() }))
        window.center()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// Closed: told, so that an app with no graph open yet can quit.
    var onClose: (() -> Void)?
    func windowWillClose(_ notification: Notification) { onClose?() }
}

private struct GitHubView: View {
    let asks: GitHubWindow.Asks
    let close: () -> Void
    @State private var isSignedIn = Account.shared.isSignedIn
    @State private var repositories: [GitHubRepository]?
    @State private var cloning: String?
    @State private var progress: CloneProgress?
    @State private var problem: String?
    @State private var newName = ""
    @State private var connecting = false

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "externaldrive.badge.icloud").font(.system(size: 34)).foregroundStyle(.tint)
            if !Account.shared.isAvailable {
                Text("This build of Weft Light can’t sign in to GitHub.").foregroundStyle(.secondary)
            } else if !isSignedIn {
                Text("Keep your notes in a GitHub repository of yours, and they are backed up and synced through it.")
                    .multilineTextAlignment(.center).foregroundStyle(.secondary)
                Button("Sign In to GitHub…") { signIn() }
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
            } else if let cloning {
                Text("Bringing down \(cloning)").font(.callout.weight(.medium))
                if let progress { ProgressView(value: min(max(progress.fraction, 0), 1)) } else { ProgressView().progressViewStyle(.linear) }
                Text(GitHubGraphs.says(progress)).font(.caption).monospacedDigit().foregroundStyle(.secondary)
            } else {
                if let unconnected = asks.unconnected { putUp(unconnected) }
                chooser
            }
            if cloning == nil {
                Button("Use a Folder on This Mac…") { useFolder() }
                .buttonStyle(.link)
            }
            if let problem { Text(problem).font(.callout).foregroundStyle(.red).multilineTextAlignment(.center) }
        }
        .padding(28)
        .frame(width: 480)
        .frame(minHeight: 300)
        .task { load() }
    }

    /// The folder open now, with no remote: put up on a new private repository.
    @ViewBuilder private func putUp(_ folder: URL) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Back up “\(folder.lastPathComponent)” to a new private repository").font(.callout.weight(.medium))
            HStack {
                TextField("Repository name", text: $newName).textFieldStyle(.roundedBorder)
                Button(connecting ? "Putting Up…" : "Put Up") { connect() }
                    .disabled(connecting || newName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .onAppear { prefill(folder) }
        Divider()
    }

    @ViewBuilder private var chooser: some View {
        if let repositories {
            Text(repositories.isEmpty ? "The GitHub App hasn’t been let into any repository yet." : "Or open the notes in one of these:")
                .font(.callout).foregroundStyle(.secondary)
            if !repositories.isEmpty {
                List(repositories, id: \.fullName) { repository in
                    Button { bringDown(repository) } label: {
                        HStack {
                            Image(systemName: repository.isPrivate ? "lock" : "book.closed").foregroundStyle(.secondary).frame(width: 18)
                            Text(repository.fullName)
                            Spacer()
                            if GitHubGraphs.isOnThisMac(repository.fullName) { Text("on this Mac").font(.caption).foregroundStyle(.secondary) }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .frame(height: 170)
            }
            HStack(spacing: 14) {
                if let install = Account.shared.installURL { Button("Choose Repositories on GitHub…") { NSWorkspace.shared.open(install) } }
                Button("Refresh") { load() }
                Button("Sign Out") { signOut() }
            }
            .buttonStyle(.link)
            .font(.callout)
        } else {
            ProgressView().controlSize(.small)
        }
    }

    private func prefill(_ folder: URL) {
        if newName.isEmpty { newName = folder.lastPathComponent.replacingOccurrences(of: " ", with: "-") }
    }

    private func signIn() {
        Account.shared.signIn { failure in
            problem = failure
            guard failure == nil else { return }
            isSignedIn = true
            asks.signedInOrOut()
            load()
        }
    }

    private func signOut() {
        Account.shared.signOut()
        isSignedIn = false
        repositories = nil
        asks.signedInOrOut()
    }

    private func useFolder() {
        close()
        asks.useFolder()
    }

    private func heard(_ now: CloneProgress) {
        if now.fraction >= (progress?.fraction ?? 0) { progress = now }
    }

    private func load() {
        guard isSignedIn else { return }
        Task {
            do {
                repositories = try await Account.shared.repositories()
            } catch {
                repositories = []
                problem = "\(error)"
            }
        }
    }

    /// Opens a repository's graph: brought down first, unless it is here already.
    private func bringDown(_ repository: GitHubRepository) {
        let folder = GitHubGraphs.folder(for: repository.fullName)
        cloning = repository.fullName
        progress = nil
        problem = nil
        Task {
            do {
                try await GitHubGraphs.clone(repository.cloneUrl, into: folder, token: Account.shared.tokenProvider) { now in
                    Task { @MainActor in heard(now) }
                }
                cloning = nil
                close()
                asks.open(folder)
            } catch {
                cloning = nil
                problem = "\(error)"
            }
        }
    }

    private func connect() {
        let name = newName.trimmingCharacters(in: .whitespaces)
        connecting = true
        problem = nil
        Task {
            do {
                let repository = try await Account.shared.createRepository(name)
                try await asks.connect(repository)
                close()
            } catch {
                problem = "\(error)"
            }
            connecting = false
        }
    }
}
