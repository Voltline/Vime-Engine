import XCTest
@testable import VimeCore

final class ChinesePhoneticCorrectionTests: XCTestCase {
    func testInitialConfusionsGeneratedOnSyllableBoundaries() {
        let cases: [(typed: String, wanted: String)] = [
            ("lanfang", "nanfang"),
            ("niunai", "liunai"),
            ("hunan", "funan"),
            ("feiji", "heiji"),
            ("lenao", "renao"),
            ("ruguo", "luguo"),
        ]
        for (typed, wanted) in cases {
            let results = ChinesePhoneticCorrection.spellings(for: typed, windows: nil)
            XCTAssertTrue(
                results.contains { $0.spelling == wanted && $0.edit == .neighbour },
                "Expected \(wanted) for \(typed), got \(results)"
            )
        }
    }

    func testDoesNotModifyFinalNOrRetroflexMedialH() {
        let jintian = ChinesePhoneticCorrection.spellings(for: "jintian", windows: nil).map(\.spelling)
        XCTAssertFalse(jintian.contains("jiltian"))
        XCTAssertFalse(jintian.contains("jintial"))

        let tiantian = ChinesePhoneticCorrection.spellings(for: "tiantian", windows: nil).map(\.spelling)
        XCTAssertTrue(tiantian.isEmpty, "tiantian has no replaceable initial in n/l/f/h/r, got \(tiantian)")

        let zhongguo = ChinesePhoneticCorrection.spellings(for: "zhongguo", windows: nil).map(\.spelling)
        XCTAssertFalse(zhongguo.contains("zfongguo"))
        XCTAssertTrue(zhongguo.isEmpty)
    }

    func testFiltersIllegalSyllables() {
        let fofo = ChinesePhoneticCorrection.spellings(for: "fofo", windows: nil).map(\.spelling)
        XCTAssertFalse(fofo.contains("hoho"))
        XCTAssertFalse(fofo.contains("hofo"))
        XCTAssertFalse(fofo.contains("foho"))
    }

    func testSkipsMixedAndAbbreviatedPinyin() {
        for input in ["jintianl", "lanf", "hunanw", "fjw", "lf", "hn"] {
            XCTAssertTrue(
                ChinesePhoneticCorrection.spellings(for: input, windows: nil).isEmpty,
                "Expected empty for non-full-pinyin input \(input)"
            )
        }
    }

    func testWindowsExcludingAndEvalKnob() {
        // Window covers only the first syllable (offset 0) of "lanfang"
        let firstOnly = ChinesePhoneticCorrection.spellings(for: "lanfang", windows: [0...1]).map(\.spelling)
        XCTAssertTrue(firstOnly.contains("nanfang"))
        XCTAssertFalse(firstOnly.contains("lanhang"))

        let deduped = ChinesePhoneticCorrection.spellings(for: "lanfang", windows: nil, excluding: ["nanfang"]).map(\.spelling)
        XCTAssertFalse(deduped.contains("nanfang"))
        XCTAssertTrue(deduped.contains("ranfang"))

        #if VIME_EVAL
        let saved = EvalKnobs.values
        defer { EvalKnobs.values = saved }
        EvalKnobs.values["zh.phoneticCorrection"] = 0
        XCTAssertFalse(ChinesePhoneticCorrection.isEnabled)
        EvalKnobs.values["zh.phoneticCorrection"] = 1
        XCTAssertTrue(ChinesePhoneticCorrection.isEnabled)
        #else
        XCTAssertTrue(ChinesePhoneticCorrection.isEnabled)
        #endif
    }
}
