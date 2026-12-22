import XCTest
@testable import VimeCore

/// Synthetic compositions with everyday words. Mirrors the offline traces
/// in the Vime repo (Artifacts/CloudStudy/claude-attribution).
final class FeedbackAttributionTests: XCTestCase {
    /// Builds the events of one composition.
    struct Trace {
        var episode: UInt64
        var time: Int64
        var field = "f1"
        var events: [FeedbackEvent] = []
        var keys = ""

        init(_ episode: UInt64, at time: Int64 = 0, field: String = "f1") {
            self.episode = episode
            self.time = time
            self.field = field
        }

        mutating func add(_ kind: FeedbackEvent.Kind, after delay: Int64 = 40) {
            time += delay
            events.append(FeedbackEvent(time: time, episode: episode, field: field, kind: kind))
        }

        func type(_ text: String) -> Trace {
            var copy = self
            for character in text {
                let position = copy.keys.count
                copy.keys.append(character)
                copy.add(.edit(.insert, position: position, keys: copy.keys))
            }
            return copy
        }

        func delete(_ count: Int = 1) -> Trace {
            var copy = self
            for _ in 0..<count {
                copy.keys.removeLast()
                copy.add(.edit(.delete, position: copy.keys.count + 1, keys: copy.keys))
            }
            return copy
        }

        func then(_ kind: FeedbackEvent.Kind, after delay: Int64 = 40) -> Trace {
            var copy = self
            copy.add(kind, after: delay)
            return copy
        }

        func list(_ generation: Int, _ items: [FeedbackListItem]) -> Trace { then(.list(generation: generation, items: items)) }
        func paint(_ generation: Int, _ first: Int = 0, _ last: Int = 4) -> Trace {
            then(.painted(generation: generation, first: first, last: last), after: 20)
        }
        func choose(_ generation: Int, _ index: Int, via: FeedbackChoice = .tap, after delay: Int64 = 500) -> Trace {
            then(.choose(generation: generation, index: index, via: via), after: delay)
        }
        func commit(_ text: String) -> Trace { then(.commit(text: text, coversInput: true), after: 1) }
    }

    static let literalLeads = [
        FeedbackListItem(text: "事情", source: .rime),
        FeedbackListItem(text: "实情", source: .sentenceCorrection, rule: .sentence),
    ]
    static let suggestionLeads = [
        FeedbackListItem(text: "实情", source: .sentenceCorrection, rule: .sentence),
        FeedbackListItem(text: "事情", source: .rime),
    ]

    func run(_ streams: [FeedbackEvent]...) -> [FeedbackDecision] {
        let attributor = FeedbackAttributor()
        return streams.flatMap { $0 }.flatMap { attributor.record($0) }
    }

    func labels(_ decisions: [FeedbackDecision]) -> [FeedbackOutcome] {
        decisions.compactMap { if case .label(let label) = $0 { label.outcome } else { nil } }
    }

    func abstentions(_ decisions: [FeedbackDecision]) -> [FeedbackAbstention] {
        decisions.compactMap { if case .abstain(let reason, _) = $0 { reason } else { nil } }
    }

    func deleted(_ count: Int, at time: Int64, field: String = "f1") -> [FeedbackEvent] {
        [FeedbackEvent(time: time, episode: 0, field: field, kind: .deletedAfterCommit(count: count))]
    }

    func shiqing(_ episode: UInt64 = 1, at time: Int64 = 0, list: [FeedbackListItem], paint: Bool = true,
                 choose index: Int, via: FeedbackChoice = .tap, after delay: Int64 = 500, commit text: String) -> Trace {
        var trace = Trace(episode, at: time).type("shiqing").list(1, list)
        if paint { trace = trace.paint(1) }
        return trace.choose(1, index, via: via, after: delay).commit(text)
    }

    // MARK: Outcomes

    func testTappedSuggestionIsExplicitAccept() {
        let decisions = run(shiqing(list: Self.literalLeads, choose: 1, commit: "实情").events)
        XCTAssertEqual(labels(decisions), [.acceptedExplicit])
    }

    func testTappingLiteralBelowSeenSuggestionRejectsThisOnce() {
        let decisions = run(shiqing(list: Self.suggestionLeads, choose: 1, commit: "事情").events)
        XCTAssertEqual(labels(decisions), [.rejectedInstance])
    }

    func testSpaceOnSeenLeadingSuggestionIsWeakAccept() {
        let decisions = run(shiqing(list: Self.suggestionLeads, choose: 0, via: .space(waited: false), commit: "实情").events)
        XCTAssertEqual(labels(decisions), [.acceptedWeak])
    }

    func testUnpaintedRetypeOnlyRetractsTheOriginalAccept() {
        let first = shiqing(list: Self.literalLeads, choose: 1, commit: "实情")
        let second = shiqing(2, at: first.time + 900, list: Self.literalLeads, paint: false, choose: 0, commit: "事情")
        let decisions = run(first.events, deleted(2, at: first.time + 400), second.events)
        XCTAssertEqual(labels(decisions), [.acceptedExplicit])
        XCTAssertEqual(abstentions(decisions), [.missingExposure])
    }

    func testUndoThenSameKeysForLiteralRejectsAndRetractsAccept() {
        let first = shiqing(list: Self.literalLeads, choose: 1, commit: "实情")
        let undo = deleted(1, at: first.time + 400) + deleted(1, at: first.time + 600)
        let second = shiqing(2, at: first.time + 900, list: Self.literalLeads, choose: 0, commit: "事情")
        let decisions = run(first.events, undo, second.events)
        XCTAssertEqual(labels(decisions), [.acceptedExplicit, .rejectedByUndo])
        XCTAssertTrue(decisions.contains { if case .retract(let label) = $0 { label.outcome == .acceptedExplicit } else { false } })
    }

    // MARK: Abstentions

    func testMissingExposureAbstains() {
        let decisions = run(shiqing(list: Self.suggestionLeads, paint: false, choose: 1, commit: "事情").events)
        XCTAssertEqual(labels(decisions), [])
        XCTAssertEqual(abstentions(decisions), [.missingExposure])
    }

    func testSuggestionNotDrawnAbstains() {
        let trace = Trace(1).type("shiqing").list(1, Self.suggestionLeads).paint(1, 1, 4).choose(1, 1).commit("事情")
        XCTAssertEqual(abstentions(run(trace.events)), [.suggestionNotSeen])
    }

    func testListSwapRightBeforeTapAbstains() {
        let decisions = run(shiqing(list: Self.literalLeads, choose: 1, after: 120, commit: "实情").events)
        XCTAssertEqual(abstentions(decisions), [.listJustChanged])
    }

    func testLateSwapBeforeSpaceAbstains() {
        // The correction took the lead 140 ms before Space: drawn, but too briefly to count as seen.
        let trace = Trace(1).type("shiqing").list(1, Self.literalLeads).paint(1)
            .list(2, Self.suggestionLeads).paint(2).choose(2, 0, via: .space(waited: false), after: 120).commit("实情")
        XCTAssertEqual(abstentions(run(trace.events)), [.exposureTooShort])
    }

    func testSpaceThatWaitedAbstains() {
        let decisions = run(shiqing(list: Self.suggestionLeads, choose: 0, via: .space(waited: true), commit: "实情").events)
        XCTAssertEqual(abstentions(decisions), [.spaceWaited])
    }

    func testRawLettersAbstain() {
        let decisions = run(shiqing(list: Self.suggestionLeads, choose: 0, via: .rawLetters, commit: "shiqing").events)
        XCTAssertEqual(abstentions(decisions), [.rawLetters])
    }

    func testRewordingAfterUndoAbstains() {
        let first = shiqing(list: Self.literalLeads, choose: 1, commit: "实情")
        let second = Trace(2, at: first.time + 900).type("shijian").list(1, [FeedbackListItem(text: "时间", source: .rime)])
            .paint(1).choose(1, 0).commit("时间")
        let decisions = run(first.events, deleted(2, at: first.time + 400), second.events)
        XCTAssertEqual(labels(decisions), [.acceptedExplicit])
        XCTAssertEqual(abstentions(decisions), [.rewordedAfterUndo])
    }

    func testEditedKeysAfterUndoAbstain() {
        let first = shiqing(list: Self.literalLeads, choose: 1, commit: "实情")
        let second = Trace(2, at: first.time + 900).type("shiqingg").delete().list(1, Self.literalLeads)
            .paint(1).choose(1, 0).commit("事情")
        XCTAssertEqual(abstentions(run(first.events, deleted(2, at: first.time + 400), second.events)), [.rewordedAfterUndo])
    }

    func testFieldChangeAbstains() {
        var trace = Trace(1).type("shiqing").list(1, Self.suggestionLeads).paint(1)
        trace.field = "f2"
        trace = trace.choose(1, 1).commit("事情")
        XCTAssertEqual(abstentions(run(trace.events)), [.fieldChanged])
    }

    // MARK: Duplicates and undo bookkeeping

    func testReplayedEpisodeCountsOnce() {
        let trace = shiqing(list: Self.suggestionLeads, choose: 1, commit: "事情")
        XCTAssertEqual(labels(run(trace.events, trace.events)), [.rejectedInstance])
    }

    func testPartialDeleteIsNotUndo() {
        let first = shiqing(list: Self.literalLeads, choose: 1, commit: "实情")
        let second = shiqing(2, at: first.time + 900, list: Self.literalLeads, choose: 0, commit: "事情")
        let decisions = run(first.events, deleted(1, at: first.time + 400), second.events)
        XCTAssertFalse(labels(decisions).contains(.rejectedByUndo))
    }

    func testDeletingPastTheCommitIsEditingEarlierText() {
        let first = shiqing(list: Self.literalLeads, choose: 1, commit: "实情")
        let decisions = run(first.events, deleted(3, at: first.time + 400))
        XCTAssertFalse(decisions.contains { if case .retract = $0 { true } else { false } })
    }

    func testUndoOutsideWindowIsIgnored() {
        let first = shiqing(list: Self.literalLeads, choose: 1, commit: "实情")
        let decisions = run(first.events, deleted(2, at: first.time + 9_000))
        XCTAssertFalse(decisions.contains { if case .retract = $0 { true } else { false } })
    }

    func testUndoneCommitPairsOnlyOnce() {
        let first = shiqing(list: Self.literalLeads, choose: 1, commit: "实情")
        let second = shiqing(2, at: first.time + 900, list: Self.literalLeads, choose: 0, commit: "事情")
        let third = shiqing(3, at: second.time + 900, list: Self.literalLeads, choose: 0, commit: "事情")
        let decisions = run(first.events, deleted(2, at: first.time + 400), second.events,
                            deleted(2, at: second.time + 400), third.events)
        XCTAssertEqual(labels(decisions).filter { $0 == .rejectedByUndo }.count, 1)
    }

    /// Two intents, one observation: rejecting this suggestion once and
    /// disliking sentence corrections in general produce the same events,
    /// so a single episode never claims more than an instance rejection.
    func testSameObservationSameLabel() {
        let once = shiqing(list: Self.suggestionLeads, choose: 1, commit: "事情")
        let dislike = shiqing(list: Self.suggestionLeads, choose: 1, commit: "事情")
        XCTAssertEqual(once.events, dislike.events)
        XCTAssertEqual(run(once.events), run(dislike.events))
    }
}
