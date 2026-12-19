import XCTest
@testable import VimeCore

/// The span sink hands each recorded interval to a host as it ends.
final class KeyboardPerformanceSpanTests: XCTestCase {
    final class Spans: @unchecked Sendable {
        let lock = NSLock()
        var values: [(stage: KeyboardPerformance.Stage, start: TimeInterval, end: TimeInterval)] = []
    }

    func testSpansArriveOnlyWhileRecording() {
        let spans = Spans()
        KeyboardPerformance.setSpanSink { stage, start, end in
            spans.lock.lock(); spans.values.append((stage, start, end)); spans.lock.unlock()
        }
        defer { KeyboardPerformance.setSpanSink(nil); KeyboardPerformance.configure(enabled: false, reset: true) }

        KeyboardPerformance.configure(enabled: false, reset: true)
        KeyboardPerformance.record(.chineseRankingWait, since: ProcessInfo.processInfo.systemUptime)
        XCTAssertTrue(spans.values.isEmpty)

        KeyboardPerformance.configure(enabled: true, reset: true)
        let start = KeyboardPerformance.start()
        XCTAssertNotNil(start)
        KeyboardPerformance.record(.chineseRankingWait, since: start)
        XCTAssertEqual(spans.values.count, 1)
        XCTAssertEqual(spans.values.first?.stage, .chineseRankingWait)
        XCTAssertEqual(spans.values.first?.start, start)
        XCTAssertGreaterThanOrEqual(spans.values.first?.end ?? 0, start ?? .infinity)
        XCTAssertEqual(KeyboardPerformance.report()["chineseRankingWait"]?["count"], 1)
    }
}
