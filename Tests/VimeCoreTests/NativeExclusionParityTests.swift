#if canImport(VimeNative)
import Foundation
import XCTest
@testable import VimeCore

/// Cross-layer exclusion, privacy, region policy, and expanded-strip token tests
/// for NativeInputSession. Compile and run on macOS with VIME_TEST_PACK set.
@MainActor
final class NativeExclusionParityTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("native-excl-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    private func engine(store: Bool = true) throws -> NativeEngine {
        guard let path = ProcessInfo.processInfo.environment["VIME_TEST_PACK"] else {
            throw XCTSkip("Set VIME_TEST_PACK to a compiled all-language dictionary")
        }
        var next: UInt64 = 0
        return try NativeEngine(dictionary: URL(fileURLWithPath: path), privateCache: folder,
                                personalStore: store ? folder.appendingPathComponent("user.vusr") : nil,
                                eventIDs: { next += 1; return next })
    }

    private func table(_ words: [String]) -> LearningExclusionList {
        LearningExclusionList(data: LearningExclusionList.encode(blocked: words, allowed: []))
    }

    func testChineseRegionExclusionsAndBlocklist() throws {
        let session = NativeInputSession(language: .chinese, engine: try engine())
        session.exclusionList = table(["你好"])
        session.chineseBlocklist = table(["世界"])
        var regionCN = false
        session.regionPolicyOverride = { regionCN }
        session.prepareForInput()

        _ = session.type("nihao")
        let token = try XCTUnwrap(session.stripPresentations.first { $0.text == "你好" }?.selectionToken)
        _ = session.chooseCandidate(token)
        XCTAssertTrue(session.stripPresentations.contains { !$0.text.isEmpty })

        // PredictionBlocklist filters "世界" even when regionCN is false.
        session.reset(preservingContext: false)
        _ = session.type("shijie")
        XCTAssertTrue(session.stripPresentations.contains { $0.text == "世界" })

        // Dynamic regionCN update picked up by prepareForInput().
        regionCN = true
        session.prepareForInput()
        _ = session.type("nihao")
        let excludedToken = try XCTUnwrap(session.stripPresentations.first { $0.text == "你好" }?.selectionToken)
        _ = session.chooseCandidate(excludedToken)
        XCTAssertTrue(session.stripPresentations.isEmpty)
    }

    func testPrivacyModeDisablesLearningAndReconversion() throws {
        let session = NativeInputSession(language: .chinese, engine: try engine())
        session.allowsLearning = false
        session.prepareForInput()
        XCTAssertEqual(session.reconvert(["ni", "hao"], chineseLayout: .fullPinyin, shuangpin: .flypy), [])
        _ = session.type("nihao")
        let token = try XCTUnwrap(session.stripPresentations.first { $0.text == "你好" }?.selectionToken)
        let edits = session.chooseCandidate(token)
        session.didApplyEdits(edits)
        XCTAssertFalse(session.hasPendingLearning)
        XCTAssertTrue(session.stripPresentations.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("user.vusr").path))
    }

    func testExpandedPanelKeepsStripTokenValid() throws {
        let session = NativeInputSession(language: .chinese, engine: try engine(store: false))
        session.reset(preservingContext: false)
        _ = session.type("nihao")
        let stripToken = try XCTUnwrap(session.stripPresentations.first?.selectionToken)
        session.setExpandedCandidates(true)
        let expandedText = session.candidatePage(offset: 0, limit: 1).first?.text
        session.setExpandedCandidates(false)
        let edits = session.chooseCandidate(stripToken)
        XCTAssertFalse(edits.isEmpty)
        XCTAssertEqual(edits, [.insert(expandedText ?? "")])
    }
}
#endif
