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

final class RimeCompositionContinuityTests: XCTestCase {
    private func engine() throws -> RimeEngine {
        guard let data = ProcessInfo.processInfo.environment["VIME_RIME_DATA"] else { throw XCTSkip("Requires Rime data") }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = directory.lastPathComponent
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock {
            RimeEngine.closeUserDictionaries()
            UserDefaults.standard.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let requests = KeyboardLearningResetRequests(defaults: defaults)
        requests.request()
        RimeEngine.reopenUserDictionaries()
        let engine = RimeEngine(data: URL(fileURLWithPath: data), userDirectory: directory, resetRequests: requests)
        _ = engine.sendAndWait(.clear)
        return engine
    }

    func testNextKeyAfterCloseResumesAtCaret() throws {
        let engine = try engine()
        _ = engine.sendAndWait(.type("nihao"))
        XCTAssertEqual(engine.sendAndWait(.setCaret(2)).caret, 2)
        RimeEngine.closeUserDictionaries()
        XCTAssertEqual(engine.sendAndWait(.type("men")).input, "nimenhao")
    }

    func testReopeningAheadOfBackspaceKeepsCaret() throws {
        let engine = try engine()
        _ = engine.sendAndWait(.type("nihao"))
        _ = engine.sendAndWait(.setCaret(2))
        RimeEngine.closeUserDictionaries()
        RimeEngine.reopenUserDictionaries()
        XCTAssertEqual(engine.sendAndWait(.backspace).input, "nhao")
    }

    func testChangingFuzzySchemaRetainsCaret() throws {
        let engine = try engine()
        _ = engine.sendAndWait(.type("nihao"))
        _ = engine.sendAndWait(.setCaret(2))
        XCTAssertEqual(engine.sendAndWait(.setFuzzy(.retroflex)).caret, 2)
        XCTAssertEqual(engine.sendAndWait(.type("men")).input, "nimenhao")
    }

    func testSpellingMissDoesNotCreateAnInput() throws {
        let engine = try engine()
        let state = engine.sendAndWait(.selectSpelling(input: "cha", text: "面包"))
        XCTAssertFalse(state.isComposing)
        XCTAssertNil(state.commit)
    }

    func testSpellingMissRetainsCaretAndCandidates() throws {
        let engine = try engine()
        _ = engine.sendAndWait(.type("nihao"))
        let before = engine.sendAndWait(.setCaret(2))
        let after = engine.sendAndWait(.selectSpelling(input: "cha", text: "面包"))
        XCTAssertEqual(after.input, before.input)
        XCTAssertEqual(after.caret, before.caret)
        XCTAssertEqual(after.candidates.first?.text, before.candidates.first?.text)
    }

    func testClosedInputReplacementDoesNotInheritOldCaret() throws {
        let engine = try engine()
        _ = engine.sendAndWait(.type("nihao"))
        _ = engine.sendAndWait(.setCaret(2))
        RimeEngine.closeUserDictionaries()
        _ = engine.sendAndWait(.setInput("cha"))
        XCTAssertFalse(RimeEngine.userDictionaryIsOpen())
        XCTAssertEqual(engine.sendAndWait(.type("dian")).input, "chadian")
    }
}

extension RimeCompositionContinuityTests {
    func testSpellingHitStillCommitsAndClearsInput() throws {
        let engine = try engine()
        _ = engine.sendAndWait(.type("shenme"))
        let result = engine.sendAndWait(.selectSpelling(input: "nihao", text: "你好"))
        XCTAssertEqual(result.commit, "你好")
        XCTAssertFalse(result.isComposing)
    }

    func testScriptChangesKeepTheExistingCaret() throws {
        let engine = try engine()
        _ = engine.sendAndWait(.type("nihao"))
        _ = engine.sendAndWait(.setCaret(2))
        XCTAssertEqual(engine.sendAndWait(.setTraditional(true)).caret, 2)
        XCTAssertEqual(engine.sendAndWait(.setTaiwanForms(true)).caret, 2)
    }
}

extension RimeCompositionContinuityTests {
    private func partial(_ engine: RimeEngine) throws -> RimeState {
        _ = engine.sendAndWait(.type("nihaoshijie"))
        let menu = engine.sendAndWait(.setCaret(2))
        let index = try XCTUnwrap(menu.candidates.firstIndex { $0.genuine == "你" })
        let result = engine.sendAndWait(.select(index))
        XCTAssertTrue(result.preedit.hasPrefix("你"))
        XCTAssertNil(result.commit)
        return result
    }

    func testReopenPreservesChosenPrefixAndSuffixMenu() throws {
        let engine = try engine()
        let before = try partial(engine)
        RimeEngine.closeUserDictionaries()
        RimeEngine.reopenUserDictionaries()
        let after = engine.sendAndWait(.setCandidateLimit(12))
        XCTAssertEqual(after.preedit, before.preedit)
        XCTAssertEqual(after.candidates.first?.text, before.candidates.first?.text)
        XCTAssertNil(after.commit)
    }

    func testPartialSelectionSurvivesFailedSpellingAndSchemaChanges() throws {
        let engine = try engine()
        let before = try partial(engine)
        for operation: RimeEngine.Command in [.selectSpelling(input: "cha", text: "面包"), .setFuzzy(.retroflex),
                                             .setTraditional(true), .setTaiwanForms(true)] {
            let restored = engine.sendAndWait(operation)
            XCTAssertEqual(restored.preedit, before.preedit)
            XCTAssertNil(restored.commit)
        }
    }

    func testReopenRestoresMultipleChoicesAndInnerCaret() throws {
        let engine = try engine()
        _ = try partial(engine)
        let menu = engine.sendAndWait(.setCaret(5))
        let choice = try XCTUnwrap(menu.candidates.firstIndex { $0.genuine == "好" })
        let result = engine.sendAndWait(.select(choice))
        XCTAssertTrue(result.preedit.hasPrefix("你好"))
        let before = engine.sendAndWait(.setCaret(8))
        RimeEngine.closeUserDictionaries()
        let after = engine.sendAndWait(.setCaret(8))
        XCTAssertEqual(after.preedit, before.preedit)
        XCTAssertEqual(after.caret, before.caret)
        XCTAssertEqual(after.candidates.first?.text, before.candidates.first?.text)
        XCTAssertNil(after.commit)
    }
}

extension RimeCompositionContinuityTests {
    func testCorrectionSelectionAfterCloseIsAUserAction() throws {
        let engine = try engine()
        _ = engine.sendAndWait(.type("niha"))
        RimeEngine.closeUserDictionaries()
        let chosen = engine.sendAndWait(.selectSpelling(input: "nihao", text: "你好"))
        XCTAssertEqual(chosen.commit, "你好")
        XCTAssertEqual(engine.sendAndWait(.type("cha")).input, "cha")
    }

    func testDeferredClearInvalidatesVowelSplitMenu() throws {
        let engine = try engine()
        let state = engine.sendAndWait(.type("ei"))
        let index = try XCTUnwrap(state.candidates.lastIndex(where: { !$0.coversInput }))
        RimeEngine.closeUserDictionaries()
        _ = engine.sendAndWait(.clear)
        XCTAssertFalse(RimeEngine.userDictionaryIsOpen())
        let selected = engine.sendAndWait(.select(index))
        XCTAssertFalse(selected.isComposing)
        XCTAssertNil(selected.commit)
    }

    func testDeferredInputDoesNotReusePreviouslyVisibleMenu() throws {
        let engine = try engine()
        _ = engine.sendAndWait(.type("nihao"))
        RimeEngine.closeUserDictionaries()
        _ = engine.sendAndWait(.setInput("cha"))
        let stale = engine.sendAndWait(.select(0))
        XCTAssertNil(stale.commit)
        XCTAssertEqual(stale.input, "cha")
        XCTAssertEqual(engine.sendAndWait(.select(0)).commit, stale.candidates.first?.text)
    }
}

extension RimeCompositionContinuityTests {
    func testDeferredOptionsCannotSelectATextFromAnUnseenMenu() throws {
        let engine = try engine()
        _ = engine.sendAndWait(.type("xuexi"))
        RimeEngine.closeUserDictionaries()
        for command: RimeEngine.Command in [.setTraditional(true), .setFuzzy(.retroflex), .setCandidateLimit(12)] {
            _ = engine.sendAndWait(command)
            XCTAssertFalse(RimeEngine.userDictionaryIsOpen())
        }
        let state = engine.sendAndWait(.select(0))
        XCTAssertEqual(state.input, "xuexi")
        XCTAssertNil(state.commit)
        XCTAssertEqual(engine.sendAndWait(.space).commit, state.candidates.first?.text)
    }

    func testUnchangedMenuRemainsSelectableAfterClosing() throws {
        let engine = try engine()
        let menu = engine.sendAndWait(.type("nihao"))
        RimeEngine.closeUserDictionaries()
        _ = engine.sendAndWait(.finishLearning)
        XCTAssertFalse(RimeEngine.userDictionaryIsOpen())
        XCTAssertEqual(engine.sendAndWait(.select(0)).commit, menu.candidates.first?.text)
    }
}
