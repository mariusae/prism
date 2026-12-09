import Foundation
import LightKit
import Prism
import Testing

@MainActor
private func graph(_ files: [String: String]) async throws -> (Graph, URL) {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("light-" + UUID().uuidString)
    for (path, text) in files {
        let file = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: file, atomically: true, encoding: .utf8)
    }
    let graph = try await Graph.open(root: root, watch: false)
    await graph.settle()
    return (graph, root)
}

@MainActor
@Test func cardsAreHeldLetGoAndFoldedInASavedRiver() async throws {
    let (graph, root) = try await graph([
        "notes/atlas.md": "# Atlas\n\n- one\n",
        "notes/bike.md": "# Bike\n\n- two\n",
    ])
    defer { try? FileManager.default.removeItem(at: root) }
    graph.makeRiver("Work")
    graph.add("notes/atlas.md", toRiver: "Work")
    graph.add("notes/bike.md", toRiver: "Work")
    graph.add("notes/atlas.md", toRiver: "Work")
    await graph.settle()
    #expect(graph.pages(ofRiver: "Work") == ["notes/atlas.md", "notes/bike.md"])
    #expect(graph.shelf().map(\.name) == ["Work"])

    graph.setFolded(true, "notes/bike.md", inRiver: "Work")
    #expect(graph.folded(inRiver: "Work") == ["notes/bike.md"])

    graph.remove("notes/atlas.md", fromRiver: "Work")
    await graph.settle()
    #expect(graph.pages(ofRiver: "Work") == ["notes/bike.md"])
    #expect(!graph.holds("Work", "notes/atlas.md"))
}

@MainActor
@Test func aCardFoundByAQueryIsHiddenWhenLetGo() async throws {
    let (graph, root) = try await graph([
        "notes/atlas.md": "---\ntags: [trip]\n---\n# Atlas\n",
        "notes/bike.md": "---\ntags: [trip]\n---\n# Bike\n",
        "rivers/Trips.md": "```query\ntag: trip\n```\n",
    ])
    defer { try? FileManager.default.removeItem(at: root) }
    #expect(Set(graph.pages(ofRiver: "Trips")) == ["notes/atlas.md", "notes/bike.md"])
    graph.remove("notes/atlas.md", fromRiver: "Trips")
    await graph.settle()
    #expect(graph.pages(ofRiver: "Trips") == ["notes/bike.md"])
    // Held again, it is shown again.
    graph.add("notes/atlas.md", toRiver: "Trips")
    await graph.settle()
    #expect(graph.pages(ofRiver: "Trips").first == "notes/atlas.md")
}

@MainActor
@Test func aNoteIsArchivedByItsField() async throws {
    let (graph, root) = try await graph(["notes/atlas.md": "# Atlas\n\n- one\n"])
    defer { try? FileManager.default.removeItem(at: root) }
    graph.mark("notes/atlas.md", "archived", true)
    #expect(graph.isMarked("notes/atlas.md", "archived"))
    #expect(graph.read("notes/atlas.md")?.contains("archived: true") == true)
    graph.mark("notes/atlas.md", "archived", false)
    #expect(!graph.isMarked("notes/atlas.md", "archived"))
}

@MainActor
@Test func riversArePutInOrderOnTheShelf() async throws {
    let (graph, root) = try await graph([:])
    defer { try? FileManager.default.removeItem(at: root) }
    for name in ["Alpha", "Beta", "Gamma"] { graph.makeRiver(name) }
    await graph.settle()
    #expect(graph.shelf().map(\.name) == ["Alpha", "Beta", "Gamma"])
    graph.order(rivers: ["Gamma", "Alpha", "Beta"])
    await graph.settle()
    #expect(graph.shelf().map(\.name) == ["Gamma", "Alpha", "Beta"])
}

@MainActor
@Test func cardsArePutInOrderInARiver() async throws {
    let (graph, root) = try await graph([
        "notes/a.md": "# A\n", "notes/b.md": "# B\n", "notes/c.md": "# C\n",
        "notes/d.md": "---\ntags: [x]\n---\n# D\n",
        "rivers/R.md": "- [[A]]\n- [[B]]\n- [[C]]\n\n```query\ntag: x\n```\n",
    ])
    defer { try? FileManager.default.removeItem(at: root) }
    #expect(graph.pages(ofRiver: "R") == ["notes/a.md", "notes/b.md", "notes/c.md", "notes/d.md"])
    graph.move("notes/c.md", inRiver: "R", before: "notes/a.md")
    await graph.settle()
    #expect(graph.pages(ofRiver: "R") == ["notes/c.md", "notes/a.md", "notes/b.md", "notes/d.md"])
    graph.move("notes/c.md", inRiver: "R", before: nil)
    await graph.settle()
    #expect(graph.pages(ofRiver: "R") == ["notes/a.md", "notes/b.md", "notes/c.md", "notes/d.md"])
    // Found by the query, put among the held: held there from then on.
    graph.move("notes/d.md", inRiver: "R", before: "notes/b.md")
    await graph.settle()
    #expect(graph.pages(ofRiver: "R") == ["notes/a.md", "notes/d.md", "notes/b.md", "notes/c.md"])
    #expect(graph.holds("R", "notes/d.md"))
    #expect(graph.read("rivers/R.md")?.contains("tag: x") == true)
}
