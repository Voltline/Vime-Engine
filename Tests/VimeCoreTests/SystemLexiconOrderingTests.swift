import XCTest
@testable import VimeCore

final class SystemLexiconOrderingTests: XCTestCase {
    override func tearDown() {
        ChineseSystemLexicon.clear()
        super.tearDown()
    }

    /// Reenter at the costly transform to force the two operations to finish
    /// in reverse order, without scheduler assumptions or sleeps.
    private func interrupt(_ action: () -> Void) {
        var visited = false
        ChineseSystemLexicon.update(replacements: [("tea", "热茶")], contacts: ["小雨"]) { _ in
            visited = true
            action()
            return ["xiaoyu"]
        }
        XCTAssertTrue(visited)
        XCTAssertTrue(ChineseSystemLexicon.contacts(for: "xiaoyu").isEmpty)
    }

    func testClearCancelsConversion() {
        interrupt { ChineseSystemLexicon.clear() }
        XCTAssertTrue(ChineseSystemLexicon.replacements(for: "tea").isEmpty)
    }

    func testEmptyUpdateCancelsConversionEvenWhenAlreadyEmpty() {
        ChineseSystemLexicon.clear()
        let revision = ChineseSystemLexicon.revision
        interrupt { ChineseSystemLexicon.update(replacements: [], contacts: []) }
        XCTAssertTrue(ChineseSystemLexicon.replacements(for: "tea").isEmpty)
        XCTAssertEqual(ChineseSystemLexicon.revision, revision)
    }

    func testLatestUpdateWins() {
        interrupt { ChineseSystemLexicon.update(replacements: [("tea", "花茶")], contacts: []) }
        XCTAssertEqual(ChineseSystemLexicon.replacements(for: "tea"), ["花茶"])
    }
}
