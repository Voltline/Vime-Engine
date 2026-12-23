import XCTest
@testable import VimeCore

/// Needs Rime's data in VIME_RIME_DATA.
final class ChineseInterruptedMergeTests: XCTestCase {
    /// A key stops a merge. The rest waits for the keyboard to hide, then goes
    /// on over as many shows as it takes.
    func testAMergeAKeyStoppedGoesOnAfterTheKeyboardHides() throws {
        guard let data = ProcessInfo.processInfo.environment["VIME_RIME_DATA"] else { throw XCTSkip("Requires Rime data") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        let defaults = UserDefaults(suiteName: root.lastPathComponent)!
        defer { try? FileManager.default.removeItem(at: root); defaults.removePersistentDomain(forName: root.lastPathComponent) }
        let learned = ChineseLearnedWords(userDirectory: root.appendingPathComponent("Rime"),
                                          pendingDirectory: root.appendingPathComponent("pending"), defaults: defaults)
        // A pending reset restarts a Rime an earlier test left running, in this folder.
        let resets = KeyboardLearningResetRequests(defaults: defaults)
        resets.request()
        let engine = RimeEngine(data: URL(fileURLWithPath: data), userDirectory: learned.userDirectory,
                                resetRequests: resets, learnedWords: learned)
        defer { RimeEngine.closeUserDictionaries() }
        _ = engine.sendAndWait(.clear)

        // Several files' worth, with the word to look for in the last.
        let common = Array("的一是不了人我在有他这中大来上国个到说们为子和你地出道也时年得就那要下以生会自着去之过家学对可")
        var lines = ""
        for a in common { for b in common { for c in common.prefix(4) { lines += "\(a)\(b)\(c)\tni hao ma\t1\n" } } }
        _ = try learned.importFile(Data((lines + "茶店早\tcha dian zao\t9\n").utf8))
        let files = learned.pendingFiles().count
        XCTAssertGreaterThan(files, 3)

        /// The keyboard shows and the user types before the merge is through.
        func showAndType() -> Int {
            engine.send(.clear) { _ in }
            _ = engine.sendAndWait(.type("a"))
            return learned.pendingFiles().count
        }
        let left = showAndType()
        XCTAssertGreaterThan(left, 0, "The key stops the merge")
        _ = engine.sendAndWait(.clear)
        XCTAssertEqual(learned.pendingFiles().count, left, "Rime does not restart between keys")

        RimeEngine.keyboardDidHide()
        let later = showAndType()
        XCTAssertGreaterThan(later, 0); XCTAssertLessThanOrEqual(later, left)
        RimeEngine.keyboardDidHide()
        _ = engine.sendAndWait(.clear)
        XCTAssertEqual(learned.pendingFiles(), [], "The rest merges")
        XCTAssertTrue(engine.sendAndWait(.type("chadianzao")).candidates.contains { $0.text == "茶店早" })
        _ = engine.sendAndWait(.clear)
    }
}
