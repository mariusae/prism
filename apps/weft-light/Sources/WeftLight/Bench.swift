import AppKit
import LightKit
import Prism

/// The budgets of docs/weft-light.md, measured: from the process's start
/// to today's card laid out, a keystroke's cost in the engine, the
/// palette's finding, a river opened. Printed; `WEFT_LIGHT_BENCH=1`.
@MainActor
enum Bench {
    static func run(_ window: MainWindow, graph: Graph) async {
        let river = window.riverController
        // Launch: until today's card is made and laid out.
        await waitUntil { !river.madeCards.isEmpty }
        report("launch to today laid out", ms: Date().timeIntervalSince(launched) * 1000, budget: 250)

        await graph.settle()
        let clock = ContinuousClock()
        // A keystroke, as the engine takes it: today's editor, a character typed.
        let draft = graph.draft(Days.today)
        let editor = draft.editor
        let end = UInt32((editor.text() as NSString).length)
        var times: [Double] = []
        for _ in 0..<50 {
            let at = UInt32((editor.text() as NSString).length)
            times.append(ms(clock.measure { _ = editor.replace(start: at, end: at, replacement: "x") }))
        }
        _ = editor.replace(start: end, end: UInt32((editor.text() as NSString).length), replacement: "")
        report("keystroke in the engine (median)", ms: median(times), budget: 8)

        // The palette: finding as each letter is typed.
        var finds: [Double] = []
        for typed in ["g", "ga", "gar", "gard", "garde", "garden"] {
            finds.append(ms(clock.measure { _ = graph.find(typed) }))
        }
        report("palette find per keystroke (max)", ms: finds.max() ?? 0, budget: 30)

        // A river: every saved river's pages, one question each.
        for entry in graph.shelf().prefix(5) {
            let took = ms(clock.measure { _ = graph.pages(ofRiver: entry.name) })
            report("river “\(entry.name)” pages (\(entry.count))", ms: took, budget: 50)
        }
        // A card's foot.
        if let path = graph.days().first {
            report("linked from, one card", ms: ms(clock.measure { _ = graph.linkedFrom(path) }), budget: 5)
        }
    }

    private static func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<500 where !condition() {
            try? await Task.sleep(for: .milliseconds(2))
        }
    }

    private static func ms(_ duration: Duration) -> Double {
        Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
    }

    private static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        return sorted.isEmpty ? 0 : sorted[sorted.count / 2]
    }

    private static func report(_ what: String, ms: Double, budget: Double) {
        let mark = ms <= budget ? "ok  " : "OVER"
        print(String(format: "%@ %8.2f ms  (budget %.0f)  %@", mark, ms, budget, what))
    }
}
