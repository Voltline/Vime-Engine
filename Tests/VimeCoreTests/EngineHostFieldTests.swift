#if os(Android) || VIME_HOST_TEST
import XCTest
@testable import VimeCore

/// VIME_HOST_TEST also exercises the host sources in a standalone Mac test
/// bundle, with temporary storage and the platform settings bridge omitted.
@MainActor
final class EngineHostFieldTests: XCTestCase {
    private func makeHost() -> EngineHost {
        let host = EngineHost()
        host.language = .japanese
        host.sessions[.japanese] = KeyboardSession(permitsLearning: false)
        return host
    }

    func testIncompleteObservationDoesNotFabricateASend() {
        let host = makeHost()
        defer { KeyboardSentMessage.shared.forget() }
        let draft = #"{"doc":"one","before":"午饭","after":"","ownDeletion":false}"#
        for partial in [#"{"doc":"one"}"#, "{}", ""] {
            host.observeDocument(draft)
            host.observeDocument(partial)
            XCTAssertNil(KeyboardSentMessage.shared.text())
            XCTAssertEqual(host.leftContext, "")
        }
        host.observeDocument(draft)
        host.observeDocument(#"{"doc":"one","before":"","after":"","ownDeletion":false}"#)
        XCTAssertEqual(KeyboardSentMessage.shared.text(), "午饭")
        _ = host.startInput()
        XCTAssertNil(KeyboardSentMessage.shared.text())
    }

    func testNewFieldCannotRestorePreviousSwipe() {
        let host = makeHost()
        host.leftContext = "茶"
        _ = host.deleteStepsBegin()
        _ = host.deleteStep(-1)
        XCTAssertEqual(host.deleteStepsTaken, [.text("茶")])
        _ = host.startInput()
        XCTAssertTrue(host.deleteStepsTaken.isEmpty)
        _ = host.deleteStep(1)
        XCTAssertTrue(host.leftContext.isEmpty)
    }

    func testPrivateFieldDropsGesturesAndDoesNotQueueTaps() {
        let host = makeHost()
        host.kanaToggle = (0, "あ", 0)
        host.deleteStepsTaken = [.keys("ka")]
        host.deleteStepsKeys = "na"
        host.setPrivateInput(true)
        XCTAssertNil(host.kanaToggle)
        XCTAssertNil(host.deleteStepsKeys)
        XCTAssertTrue(host.deleteStepsTaken.isEmpty)
        host.letterTapDone(#"{"letter":"a","raw":"a","body":[0,0,20,20],"x":10,"y":10,"pad":true}"#)
        XCTAssertTrue(host.hitTracker.pendingTaps.isEmpty)
        XCTAssertFalse(host.hitTracker === makeHost().hitTracker)
    }

    func testInactiveSessionCannotPublishEditsIntoAnotherLanguage() throws {
        let host = EngineHost()
        host.language = .japanese
        let original = host.session
        let commit = try XCTUnwrap(original.onCommittedEdits)
        let refresh = try XCTUnwrap(original.onCandidatesChange)
        var updates = 0
        host.onUpdate = { _ in updates += 1 }
        host.sessions[.korean] = KeyboardSession(permitsLearning: false)
        host.language = .korean
        commit(.init(hostEpoch: original.hostEpoch, edits: [.insert("茶")]))
        refresh()
        XCTAssertEqual(updates, 0)
        host.language = .japanese
        refresh()
        XCTAssertEqual(updates, 1)
    }

    func testStartResetsInactiveCompositions() {
        let host = makeHost()
        let inactive = KeyboardSession(permitsLearning: false)
        host.sessions[.chinese] = inactive
        _ = inactive.type("ka")
        XCTAssertTrue(inactive.isComposing)
        _ = host.startInput()
        XCTAssertFalse(inactive.isComposing)
    }
}
#endif

#if VIME_HOST_TEST
extension EngineHostFieldTests {
    func testStepwiseDeletionPreservesPendingAndCompletedGlides() async throws {
        guard let data = ProcessInfo.processInfo.environment["VIME_RIME_DATA"] else { throw XCTSkip("Requires Rime data") }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer {
            RimeEngine.closeUserDictionaries()
            try? FileManager.default.removeItem(at: folder)
        }
        RimeEngine.reopenUserDictionaries()
        let engine = RimeEngine(data: URL(fileURLWithPath: data), userDirectory: folder,
                                resetRequests: .init(defaults: .standard), permitsLearning: false)
        let input = ChineseInputSession(engine: engine, exclusionsApply: { false })
        let host = EngineHost()
        host.language = .chinese
        host.sessions[.chinese] = input
        host.leftContext = "tea"
        let centers = Dictionary(uniqueKeysWithValues: "abcdefghijklmnopqrstuvwxyz".enumerated().map {
            ($0.element, CGPoint(x: $0.offset % 10 * 40, y: $0.offset / 10 * 50))
        })
        let layout = GlideTypingClassifier.Layout(centers: centers, keySize: CGSize(width: 40, height: 50))
        func glide() {
            input.glidePinyin("nihao".compactMap { centers[$0] }, layout: layout, lexicon: GlideLexicon(text: "nihao\t200\n"))
        }
        glide()
        XCTAssertTrue(input.hasPendingGlide)
        _ = host.deleteStepsBegin()
        _ = host.deleteStep(-2)
        XCTAssertEqual(host.leftContext, "tea")
        XCTAssertFalse(input.hasPendingGlide)
        input.reset()
        glide()
        for _ in 0..<500 where input.hasPendingGlide || !input.candidatesAreCurrent {
            try await Task.sleep(for: .milliseconds(4))
        }
        XCTAssertEqual(input.raw, "nihao")
        _ = host.deleteStepsBegin()
        _ = host.deleteStep(-4)
        XCTAssertEqual(host.deleteStepsTaken, [.keys("nihao")])
        _ = host.deleteStep(1)
        XCTAssertEqual(input.raw, "nihao")
        input.reset()
        _ = input.type("nihao")
        _ = input.moveCaret(toPreeditOffset: 2)
        _ = host.deleteStepsBegin()
        _ = host.deleteStep(-4)
        XCTAssertEqual(input.raw, "hao")
        XCTAssertEqual(host.deleteStepsTaken, [.keys("i"), .keys("n")])
        _ = host.deleteStep(2)
        XCTAssertEqual(input.raw, "nihao")
    }
}
#endif
