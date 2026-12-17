import Foundation
import XCTest
@testable import VimeCore

final class M4ModelTests: XCTestCase {
    private func resources() throws -> Bundle {
        guard let path = ProcessInfo.processInfo.environment["M4_MODEL_BUNDLE"] else {
            throw XCTSkip("Set M4_MODEL_BUNDLE to the model resource bundle")
        }
        return try XCTUnwrap(Bundle(path: path))
    }

    func testCleanupDoesNotLoadOrReplaceAModel() throws {
        typealias Worker = JapaneseCandidateWorker
        let storage = Worker.LanguageModelStorage.shared
        let bundle = try resources()
        let queue = Worker.modelQueue
        let previous = Worker.LanguageModelStorage.testBundle
        defer {
            queue.sync {
                storage.release()
                Worker.LanguageModelStorage.testBundle = previous
            }
        }
        let count = queue.sync {
            storage.release()
            Worker.LanguageModelStorage.testBundle = bundle
            return storage.resourceState(engineLoaded: false).modelLoadCount
        }
        ChineseCandidateRanking.forgetPrefix()
        queue.sync {
            XCTAssertEqual(storage.resourceState(engineLoaded: false).modelLoadCount, count)
            XCTAssertNotNil(storage.japaneseV6Model)
        }
        ChineseCandidateRanking.forgetPrefix()
        queue.sync {
            XCTAssertTrue(storage.isReady(for: .japanese))
            XCTAssertEqual(storage.resourceState(engineLoaded: false).modelLoadCount, count + 1)
        }
    }

    func testChineseSharedHeadScores() throws {
        let model = try ChineseLanguageModel(bundle: resources())
        let head = "今天下午我们一起去公园散步然后去"
        let words = ["喝茶", "吃饭", "买水果", "看电影", "看书", "打球", "跑步", "吃面"].map { head + $0 }
        for context in ["", "天气不错，"] {
            model.batch.reusesPrefixes = false
            let full = try model.scores(context: context, candidates: words)
            model.batch.reusesPrefixes = true
            let before = model.batch.prefixTokensRun
            let split = try model.scores(context: context, candidates: words)
            XCTAssertGreaterThan(model.batch.prefixTokensRun, before)
            for (a, b) in zip(split, full) {
                XCTAssertTrue(model.batch.tolerance.accepts(Float(a), reference: Float(b)))
            }
            XCTAssertEqual(split.indices.sorted { split[$0] > split[$1] }, full.indices.sorted { full[$0] > full[$1] })
        }
        XCTAssertThrowsError(try model.scores(context: "", candidates: words, cancelled: { true }))
    }

    func testJapanesePromptLengths() throws {
        let model = try JapaneseLanguageModelV6(bundle: resources())
        let words = ["朝", "朝食", "昼食", "", "食事", "食べに行く", "食べる"]
        for context in ["", String(repeating: "朝ご飯", count: 100)] {
            let inputs = try model.taskScoreInputs(reading: "アサ", context: context, candidates: words)
            XCTAssertNil(inputs[3])
            XCTAssertNotNil(inputs[0])
            for input in inputs.compactMap({ $0 }) {
                let expected = try model.promptIDs(reading: "あさ", context: context,
                                                   limit: JapaneseLanguageModelV6.contextLength + 1,
                                                   minOutputRoom: input.outputIDs.count)
                XCTAssertEqual(input.promptIDs, expected)
            }
        }
    }
}
