import XCTest
@testable import VimeCore

final class NineKeyPinyinTests: XCTestCase {
    func testSingleLettersOnFirstKey() {
        XCTAssertEqual(Array(NineKeyPinyin.options(for: "8").suffix(3)), ["t", "u", "v"])
        XCTAssertTrue(NineKeyPinyin.options(for: "4").contains("i"))
        XCTAssertEqual(NineKeyPinyin.input("8", picking: "u"), "u'")
    }
}
