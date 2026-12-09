import Foundation
import LightKit
import Prism
import Testing

@MainActor
@Test func aFolderConnectedToARemoteGoesUpAndComesDownWhole() async throws {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent("light-sync-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: base) }
    let bare = base.appendingPathComponent("remote.git")
    try FileManager.default.createDirectory(at: bare, withIntermediateDirectories: true)
    let git = Process()
    git.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    git.arguments = ["init", "--bare", "-q", "-b", "main", bare.path]
    try git.run()
    git.waitUntilExit()

    // A graph on this Mac, with a note in it and no remote.
    let here = base.appendingPathComponent("here")
    var graph = try await Graph.open(root: here, watch: false)
    _ = try graph.engine.write(path: "notes/atlas.md", content: "# Atlas\n\n- one\n")
    await graph.settle()
    #expect(graph.engine.remoteUrl() == nil)
    graph.close()

    try await GitHubGraphs.connect(here, to: bare.path)
    graph = try await Graph.open(root: here, watch: false)
    #expect(graph.engine.remoteUrl() == bare.path)
    let report = try graph.engine.syncNow(full: false)
    _ = report
    graph.close()

    // Brought down elsewhere: the note is there.
    let there = base.appendingPathComponent("there")
    try await GitHubGraphs.clone(bare.path, into: there, token: nil)
    #expect(try String(contentsOf: there.appendingPathComponent("notes/atlas.md"), encoding: .utf8).contains("Atlas"))
    #expect(!FileManager.default.fileExists(atPath: base.appendingPathComponent(".there.partial").path))
}
