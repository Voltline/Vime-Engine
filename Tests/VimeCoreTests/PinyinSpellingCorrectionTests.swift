import XCTest
@testable import VimeCore

final class PinyinSpellingCorrectionTests: XCTestCase {
    func testUnparseableFullPinyinInputsRecoverViaOneEdit() {
        let cases: [(typed: String, wanted: String)] = [
            ("wanshanghihuoguo", "wanshangchihuoguo"),
            ("jintianmaiianshuiguo", "jintianmaianshuiguo"),
            ("jintianzadoianshui", "jintianzaodianshui"),
            ("jidefuixdanci", "jidefuxidanci"),
            ("dianyingjiiankaishi", "dianyingjiankaishi"),
            ("geiwoliukauidangao", "geiwoliukuaidangao"),
            ("xiaciyiiqiwan", "xiaciyiqiwan"),
            ("xiyijiingle", "xiyijitingle"),
            ("shengriukaileya", "shengrikuaileya"),
        ]
        for (typed, wanted) in cases {
            XCTAssertNil(PinyinSpellingCorrection.abbreviationCount(Array(typed)),
                         "\(typed) should be unparseable before correction")
            let spellings = PinyinSpellingCorrection.sentenceSpellings(for: typed)
            XCTAssertFalse(spellings.isEmpty, "Expected candidates for \(typed)")
            XCTAssertTrue(spellings.contains { $0.spelling == wanted },
                          "Expected \(wanted) for \(typed), got \(spellings.prefix(8))")
            for item in spellings {
                XCTAssertEqual(PinyinSpellingCorrection.abbreviationCount(Array(item.spelling)), 0,
                               "Expected fewest (0) abbreviations for \(typed) -> \(item.spelling)")
            }
        }
    }

    func testValidFullAndMixedPinyinBehaviorPreserved() {
        XCTAssertEqual(PinyinSpellingCorrection.abbreviationCount(Array("nihaoshijie")), 0)
        XCTAssertTrue(PinyinSpellingCorrection.sentenceSpellings(for: "nihaoshijie")
            .contains { $0.spelling == "nihaoshijie" } == false)

        let mixed = PinyinSpellingCorrection.sentenceSpellings(for: "zakzhang")
        XCTAssertFalse(mixed.isEmpty)
        XCTAssertEqual(PinyinSpellingCorrection.abbreviationCount(Array("zakzhang")), 1)
        XCTAssertTrue(mixed.allSatisfy {
            (PinyinSpellingCorrection.abbreviationCount(Array($0.spelling)) ?? .max) == 0
        })
    }

    func testIrrecoverableGarbageReturnsEmpty() {
        XCTAssertNil(PinyinSpellingCorrection.abbreviationCount(Array("iiiii")))
        XCTAssertTrue(PinyinSpellingCorrection.sentenceSpellings(for: "iiiii").isEmpty)
    }
}
