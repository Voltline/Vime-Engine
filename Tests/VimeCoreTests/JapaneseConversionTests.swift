import Foundation
import KanaKanjiConverterModule
import XCTest
@testable import VimeCore

final class JapaneseConversionTests: XCTestCase {
    func testDictionaryAndExpandedPrefixes() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let engine = JapaneseCandidateEngine(memoryDirectoryURL: directory,
            userDictionary: JapaneseUserDictionaryStore(directory: directory))
        var input = ComposingText()
        RomajiConverter.insert("tenki", into: &input)
        let base = engine.candidates(for: input, revision: 1, includeCorrections: false)
        XCTAssertTrue(base.contains { $0.text == "天気" })
        RomajiConverter.insert("desu", into: &input)
        let list = engine.candidates(for: input, revision: 2, includeCorrections: false)
        _ = engine.addingPrefixCandidates(to: list, for: input, katakana: false, revision: 2)
        let prefixes = engine.currentPool.dropFirst(list.count)
        XCTAssertFalse(prefixes.isEmpty)
        for item in prefixes {
            XCTAssertEqual(item.queryReading, "テンキデス")
            XCTAssertEqual(item.scopeReading, String("テンキデス".prefix(item.consumedReadingCount)))
            XCTAssertEqual(item.remainingComposition.convertTarget, String(input.convertTarget.dropFirst(item.consumedReadingCount)))
        }
    }

    func testNumberReadingDoesNotLoseTheKanaAfterShi() {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let engine = JapaneseCandidateEngine(memoryDirectoryURL: directory,
            userDictionary: JapaneseUserDictionaryStore(directory: directory))
        var input = ComposingText()
        input.insertAtCursorPosition("しまる", inputStyle: .direct)
        let result = engine.baseConversion(of: input, explicitScope: false).0
        XCTAssertTrue(result.mainResults.contains { $0.text == "40" })
    }
}
