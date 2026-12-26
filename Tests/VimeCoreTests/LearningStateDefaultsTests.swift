import Foundation
import XCTest
@testable import VimeCore

final class LearningStateDefaultsTests: XCTestCase {
    func testLearningStateSurvivesRelaunchAndSettingsStayOut() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("state.plist"), suite = UUID().uuidString
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: suite) }
        func open() throws -> LearningStateDefaults { try XCTUnwrap(LearningStateDefaults(suiteName: suite, file: file)) }

        let first = try open()
        let requests = KeyboardLearningResetRequests(defaults: first)
        first.set(Data([1, 2]), forKey: "m8.active.forms.v1")
        first.set("clear", forKey: "m8.semantic.clearID")
        first.set(true, forKey: "vime.personalization.spelling")
        requests.chinese.request()
        requests.queueJapaneseForgets([("よみ", "読み")])
        let id = try XCTUnwrap(requests.chinese.requestID)
        first.drainForTesting()

        let second = try open()
        let reopened = KeyboardLearningResetRequests(defaults: second)
        XCTAssertEqual(second.data(forKey: "m8.active.forms.v1"), Data([1, 2]))
        XCTAssertEqual(second.string(forKey: "m8.semantic.clearID"), "clear")
        XCTAssertTrue(second.bool(forKey: "vime.personalization.spelling"))
        XCTAssertEqual(reopened.chinese.pendingID(for: "keyboard"), id)
        XCTAssertEqual(reopened.japaneseForgets, [["よみ", "読み"]])
        reopened.chinese.complete(id, for: "keyboard")
        reopened.removeJapaneseForgets([["よみ", "読み"]])
        second.drainForTesting()
        let saved = try XCTUnwrap(PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil) as? [String: Any])
        XCTAssertNil(saved["vime.personalization.spelling"])
        XCTAssertNil(saved["vime.japaneseLearning.forgets"])
        XCTAssertNil(KeyboardLearningResetRequests(defaults: try open()).chinese.pendingID(for: "keyboard"))

        // A damaged file is set aside, never written over.
        try Data("damaged".utf8).write(to: file)
        let third = try open()
        XCTAssertNil(third.data(forKey: "m8.active.forms.v1"))
        third.set(Data([3]), forKey: "m8.active.forms.v1")
        third.drainForTesting()
        XCTAssertEqual(try Data(contentsOf: file.appendingPathExtension("damaged")), Data("damaged".utf8))
        XCTAssertEqual(try open().data(forKey: "m8.active.forms.v1"), Data([3]))
    }
}

extension LearningStateDefaultsTests {
    func testForgetsBeyondOneBatchSurviveAcknowledgement() throws {
        let suite = UUID().uuidString
        let settings = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { settings.removePersistentDomain(forName: suite) }
        let requests = KeyboardLearningResetRequests(defaults: settings)
        let size = KeyboardLearningResetRequests.forgetBatchSize
        requests.queueJapaneseForgets((0...size).map { ("おちゃ", "茶" + String($0)) })
        XCTAssertEqual(requests.japaneseForgets.count, size + 1)
        requests.removeJapaneseForgets(Array(requests.japaneseForgets.prefix(size)))
        XCTAssertEqual(requests.japaneseForgets, [["おちゃ", "茶" + String(size)]])
    }
}
