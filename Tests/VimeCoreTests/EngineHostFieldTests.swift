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
