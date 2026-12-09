import AuthenticationServices
import Foundation
import Prism
import Security
#if os(macOS)
import AppKit
#endif

/// What the build was told of the world outside the graph: the GitHub App
/// to sign in through, and the relay that says when another device has
/// pushed. Put in Info.plist by scripts/build-app.sh, from a file never
/// committed; a build without them backs nothing up.
public enum Setup {
    private static func info(_ key: String) -> String {
        (Bundle.main.object(forInfoDictionaryKey: key) as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
    }

    static var clientID: String { info("GitHubClientID") }
    static var clientSecret: String { info("GitHubClientSecret") }
    static var appSlug: String { info("GitHubAppSlug") }
    public static var relayHost: String? {
        let host = info("SyncRelayHost")
        return host.isEmpty ? nil : host
    }

    public static var hasGitHub: Bool { !clientID.isEmpty }

    /// Where GitHub sends the browser back to: the GitHub App's callback URL, as Weft's.
    static let callbackScheme = "com.mariusae.reflect"
    static var redirectURI: String { "\(callbackScheme)://oauth/callback" }
}

/// The keychain, as the engine's account keeps its tokens in it: one opaque string.
final class KeychainVault: TokenVault, @unchecked Sendable {
    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "\(Bundle.main.bundleIdentifier ?? "com.mariusae.weft-light").github",
         kSecAttrAccount as String: "tokens"]
    }

    func load() -> String? {
        var found: AnyObject?
        var query = query
        query[kSecReturnData as String] = true
        guard SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess, let data = found as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func save(tokens: String?) {
        SecItemDelete(query as CFDictionary)
        guard let tokens else { return }
        var item = query
        item[kSecValueData as String] = Data(tokens.utf8)
        SecItemAdd(item as CFDictionary, nil)
    }
}

/// The GitHub account the graph is backed up as. Its tokens and their
/// renewal are the engine's; this is the browser sheet to sign in through.
@MainActor
public final class Account {
    public static let shared = Account()

    let github: GitHubAccount?
    public private(set) var isSignedIn = false
    public private(set) var login: String?
    private var session: ASWebAuthenticationSession?
    private let anchor = Anchor()

    private init() {
        let environment = ProcessInfo.processInfo.environment
        // A scripted run — a snapshot, a benchmark — leaves the keychain alone.
        let scripted = environment["WEFT_LIGHT_SNAP"] != nil || environment["WEFT_LIGHT_BENCH"] != nil
        guard Setup.hasGitHub, !scripted else {
            github = nil
            return
        }
        let github = GitHubAccount(clientId: Setup.clientID, clientSecret: Setup.clientSecret, vault: KeychainVault())
        self.github = github
        isSignedIn = github.isSignedIn()
        if isSignedIn { whoAmI() }
    }

    /// Whether this build can sign in at all.
    public var isAvailable: Bool { github != nil }

    /// The token the engine syncs with: asked for on its threads, renewed there.
    public var tokenProvider: TokenProvider? {
        guard let github, isSignedIn else { return nil }
        return Provider(github: github)
    }

    private final class Provider: TokenProvider, @unchecked Sendable {
        let github: GitHubAccount
        init(github: GitHubAccount) { self.github = github }
        func token() throws -> String { try github.accessToken() }
    }

    private func whoAmI() {
        guard let github else { return }
        Task.detached {
            let user = try? github.user()
            await MainActor.run { self.login = user?.login }
        }
    }

    /// Signs in through GitHub's own pages, in the system's browser sheet;
    /// `done` is told how it went — nil once signed in, else what to say.
    public func signIn(done: @escaping @MainActor (String?) -> Void) {
        guard let github, session == nil else { return }
        guard let begun = try? github.beginSignIn(redirectUri: Setup.redirectURI), let url = URL(string: begun.url) else {
            return done("Couldn’t start signing in.")
        }
        let session = ASWebAuthenticationSession(url: url, callback: .customScheme(Setup.callbackScheme)) { [weak self] back, error in
            Task { @MainActor in
                guard let self else { return }
                self.session = nil
                let items = back.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems } ?? []
                let value = { (name: String) in items.first { $0.name == name }?.value }
                guard let code = value("code"), value("state") == begun.state else {
                    // Closed by the person: nothing to say.
                    if (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin { return }
                    return done(value("error_description") ?? error?.localizedDescription ?? "GitHub didn’t sign you in.")
                }
                let outcome: Result<Void, Error> = await Task.detached { Result { try github.finishSignIn(code: code, redirectUri: Setup.redirectURI, verifier: begun.verifier) } }.value
                switch outcome {
                case .success:
                    self.isSignedIn = true
                    self.whoAmI()
                    done(nil)
                case .failure(let error):
                    done("\(error)")
                }
            }
        }
        session.presentationContextProvider = anchor
        self.session = session
        if !session.start() {
            self.session = nil
            done("Couldn’t open GitHub’s sign-in page.")
        }
    }

    public func signOut() {
        github?.signOut()
        isSignedIn = false
        login = nil
    }

    private final class Anchor: NSObject, ASWebAuthenticationPresentationContextProviding {
        func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
            #if os(macOS)
            return MainActor.assumeIsolated { NSApp.keyWindow ?? NSApp.windows.first ?? ASPresentationAnchor() }
            #else
            return ASPresentationAnchor()
            #endif
        }
    }
}
