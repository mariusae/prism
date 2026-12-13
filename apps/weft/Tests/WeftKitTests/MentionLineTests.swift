import XCTest
@testable import WeftKit

/// The names in "Linked from": short enough that several fit.
@MainActor
final class MentionLineTests: XCTestCase {
    func testALongNameIsCutAtAWord() {
        XCTAssertEqual(MentionLine.short("Ada Lovelace", to: 40), "Ada Lovelace")
        XCTAssertEqual(MentionLine.short("Feedback on the phone, and on the Mac too, pasted", to: 40), "Feedback on the phone, and on the Mac…")
        XCTAssertEqual(MentionLine.short("Feedback on the phone, and more of it", to: 24), "Feedback on the phone…")
        XCTAssertEqual(MentionLine.short(String(repeating: "a", count: 50), to: 10), "aaaaaaaaaa…")
    }
}
