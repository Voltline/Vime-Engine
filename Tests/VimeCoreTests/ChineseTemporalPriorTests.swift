import Foundation
import XCTest
@testable import VimeCore

final class ChineseTemporalPriorTests: XCTestCase {

    // MARK: - Helpers

    /// Parses an ISO-8601 UTC+8 calendar date at noon CST (`YYYY-MM-DDT12:00:00+08:00`).
    private func cstDate(_ iso: String) -> Date {
        let parts = iso.split(separator: "-").map { Int($0)! }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        return cal.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12))!
    }

    /// Parses an exact UTC timestamp (`YYYY-MM-DD HH:MM:SSZ`).
    private func utcDate(_ y: Int, _ m: Int, _ d: Int, _ hh: Int, _ mm: Int, _ ss: Int) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        return cal.date(from: DateComponents(year: y, month: m, day: d, hour: hh, minute: mm, second: ss))!
    }

    // MARK: - 1. Festival Dates, Cross-Year, Lunar, Leap-Month & Floating Holidays

    func testCalendarAnchorsCrossYearLunarAndLeapMonth() {
        let prior = ChineseTemporalPrior(table: .bundledDefault)
        XCTAssertTrue(prior.table.isValid)

        struct Check {
            let date: String
            let event: String
            let expectedOffset: Int
            let expectedActive: Bool
        }
        let checks: [Check] = [
            // Cross-year: Dec 2026 -> Jan 1 2027 元旦 (-7d)
            Check(date: "2026-12-25", event: "yuandan", expectedOffset: -7, expectedActive: true),
            // Cross-year: Jan 2 2027 -> Dec 25 2026 圣诞 (+8d, outside medium(15,3))
            Check(date: "2027-01-02", event: "christmas", expectedOffset: +8, expectedActive: false),
            // Lunar cross-year: Jan 2026 Laba (Lunar 2025-12-08 = 2026-01-26)
            Check(date: "2026-01-20", event: "laba", expectedOffset: -6, expectedActive: true),
            // Double Laba in Gregorian 2022 (2022-01-10 & 2022-12-30)
            Check(date: "2022-01-10", event: "laba", expectedOffset: 0, expectedActive: true),
            Check(date: "2022-12-26", event: "laba", expectedOffset: -4, expectedActive: true),
            Check(date: "2022-12-30", event: "laba", expectedOffset: 0, expectedActive: true),
            // Zero Laba in Gregorian 2023 -> 2023-01-02 is +3d after 2022-12-30!
            Check(date: "2023-01-02", event: "laba", expectedOffset: +3, expectedActive: true),
            Check(date: "2023-01-03", event: "laba", expectedOffset: +4, expectedActive: false),
            // 2033 leap 11th month pushes Laba to 2034-01-27
            Check(date: "2034-01-20", event: "laba", expectedOffset: -7, expectedActive: true),
            Check(date: "2034-01-27", event: "laba", expectedOffset: 0, expectedActive: true),
            // 29-day Lunar December (2025-2029): 除夕 = 春节 - 1d (2026-02-16)
            Check(date: "2026-02-16", event: "chuxi", expectedOffset: 0, expectedActive: true),
            Check(date: "2026-02-19", event: "chuxi", expectedOffset: +3, expectedActive: true),
            Check(date: "2026-02-20", event: "chuxi", expectedOffset: +4, expectedActive: false),
            Check(date: "2028-01-25", event: "chuxi", expectedOffset: 0, expectedActive: true),
            // Early CNY crossing Dec->Jan
            Check(date: "2027-12-30", event: "chunjie", expectedOffset: -27, expectedActive: false),
            Check(date: "2028-01-11", event: "chunjie", expectedOffset: -15, expectedActive: true),
            Check(date: "2028-01-10", event: "chunjie", expectedOffset: -16, expectedActive: false),
            // Solar terms (UTC+8)
            Check(date: "2026-04-05", event: "qingming", expectedOffset: 0, expectedActive: true),
            Check(date: "2026-08-07", event: "liqiu", expectedOffset: 0, expectedActive: true),
            Check(date: "2026-12-22", event: "dongzhi", expectedOffset: 0, expectedActive: true),
            Check(date: "2024-12-21", event: "dongzhi", expectedOffset: 0, expectedActive: true),
            // Floating holidays (not hardcoded)
            Check(date: "2028-05-14", event: "mothers_day", expectedOffset: 0, expectedActive: true),
            Check(date: "2025-06-15", event: "fathers_day", expectedOffset: 0, expectedActive: true),
        ]

        for c in checks {
            let day = ChineseTemporalPrior.epochDay(for: cstDate(c.date))!
            let off = prior.nearestOffset(event: c.event, epochDay: day)
            XCTAssertEqual(off, c.expectedOffset, "Offset mismatch for \(c.event) on \(c.date)")
            let w = prior.activeWeight(event: c.event, date: cstDate(c.date))
            XCTAssertEqual(w > 0, c.expectedActive, "Active window mismatch for \(c.event) on \(c.date)")
        }
    }

    // MARK: - 2. Timezone Boundaries (Fixed UTC+8 regardless of host TZ)

    func testUTC8MidnightBoundaries() {
        let prior = ChineseTemporalPrior(table: .bundledDefault)

        // 2026-02-15 15:59:59Z == 2026-02-15 23:59:59 UTC+8 (offset -1, weight 0.95)
        let beforePeak = utcDate(2026, 2, 15, 15, 59, 59)
        let wBefore = prior.activeWeight(event: "chuxi", date: beforePeak)
        XCTAssertEqual(wBefore, 0.95, accuracy: 1e-9)

        // 2026-02-15 16:00:00Z == 2026-02-16 00:00:00 UTC+8 (offset 0, weight 1.0)
        let atPeak = utcDate(2026, 2, 15, 16, 0, 0)
        XCTAssertEqual(prior.activeWeight(event: "chuxi", date: atPeak), 1.0, accuracy: 1e-9)

        // 2026-02-19 15:59:59Z == 2026-02-19 23:59:59 UTC+8 (offset +3, weight 0.25)
        let lastActiveSecond = utcDate(2026, 2, 19, 15, 59, 59)
        XCTAssertEqual(prior.activeWeight(event: "chuxi", date: lastActiveSecond), 0.25, accuracy: 1e-9)

        // 2026-02-19 16:00:00Z == 2026-02-20 00:00:00 UTC+8 (offset +4, expired = 0.0)
        let firstExpiredSecond = utcDate(2026, 2, 19, 16, 0, 0)
        XCTAssertEqual(prior.activeWeight(event: "chuxi", date: firstExpiredSecond), 0.0, accuracy: 1e-9)
    }

    // MARK: - 3. Expiration, Model Version Mismatch & Resource Corruption Fallbacks

    func testExpirationAndInvalidResourceFallbacks() {
        let prior = ChineseTemporalPrior(table: .bundledDefault)
        let p0ChuXi = prior.table.emptyPriors["除夕"]!
        let p0ChuXi0 = prior.table.emptyPriors["出席"]!
        let strongFestSlots: [ChineseTemporalPrior.CandidateSlot] = [
            .init(index: 0, text: "出席", plainPlace: 0, modelScore: p0ChuXi0 - 1.0),
            .init(index: 1, text: "除夕", plainPlace: 1, modelScore: p0ChuXi + 1.5),
        ]

        // Pre-epoch & post-expiry dates must fail closed with .expiredDate
        for expired in [cstDate("2019-12-31"), Date(timeIntervalSince1970: 0), cstDate("2041-01-01"), cstDate("2099-02-17"), Date.distantFuture, Date.distantPast] {
            let res = prior.evaluate(slots: strongFestSlots, context: "盼着", modelVersion: "v2", date: expired)
            XCTAssertTrue(res.bonuses.isEmpty, "Expired date \(expired) must yield empty bonuses")
            XCTAssertEqual(res.fallbackReason, .expiredDate)
        }

        // Model version mismatch ("v3", "v1", nil) must fail closed
        for badVer in [nil, "v1", "v3", ""] as [String?] {
            let res = prior.evaluate(slots: strongFestSlots, context: "盼着", modelVersion: badVer, date: cstDate("2026-02-16"))
            XCTAssertTrue(res.bonuses.isEmpty)
            XCTAssertEqual(res.fallbackReason, .modelVersionMismatch)
        }

        // Corrupted JSON, unsupported schemaVersion, unsorted anchors -> fail closed
        XCTAssertNil(ChineseTemporalPrior(resourceData: Data("not-json".utf8)))
        let badSchema = ChineseTemporalPrior.Table(
            schemaVersion: 99, modelVersion: "v2", validFromEpochDay: 0, validThroughEpochDay: 100,
            anchors: ["chuxi": [10]], wordEvents: ["除夕": "chuxi"], emptyPriors: ["除夕": -10, "出席": -10]
        )
        XCTAssertFalse(badSchema.isValid)
        XCTAssertEqual(
            ChineseTemporalPrior(table: badSchema).evaluate(slots: strongFestSlots, context: "盼着", modelVersion: "v2", date: cstDate("2026-02-16")).fallbackReason,
            .invalidTable
        )

        let unsorted = ChineseTemporalPrior.Table(
            schemaVersion: 1, modelVersion: "v2", validFromEpochDay: 0, validThroughEpochDay: 100,
            anchors: ["chuxi": [50, 10]], wordEvents: ["除夕": "chuxi"], emptyPriors: ["除夕": -10, "出席": -10]
        )
        XCTAssertFalse(unsorted.isValid)

        // JSON round-trip of bundledDefault preserves exact equality
        let encoded = try! JSONEncoder().encode(ChineseTemporalPrior.Table.bundledDefault)
        let decoded = ChineseTemporalPrior.Table.decode(from: encoded)
        XCTAssertEqual(decoded, ChineseTemporalPrior.Table.bundledDefault)
    }

    // MARK: - 4. S3b Context Support, Original Rank Protection & Counterexamples

    func testS3bContextSupportAndOriginalRankProtection() {
        let prior = ChineseTemporalPrior(table: .bundledDefault)
        let p0Fest = prior.table.emptyPriors["返乡"]!
        let p0Comp = prior.table.emptyPriors["反响"]!

        // Counterexample 1: 获得 + fanxiang -> 反响
        // delta_lm = +0.4521 > 0, YET pmiLift = -0.1006 < 0.25 -> S3b MUST NOT boost!
        let huodeSlots: [ChineseTemporalPrior.CandidateSlot] = [
            .init(index: 0, text: "反响", plainPlace: 0, modelScore: p0Comp + 0.55),
            .init(index: 1, text: "返乡", plainPlace: 1, modelScore: p0Fest + 0.4494), // lift = -0.1006
        ]
        let huodeRes = prior.evaluate(slots: huodeSlots, context: "获得", modelVersion: "v2", date: cstDate("2026-02-17"))
        XCTAssertTrue(huodeRes.bonuses.isEmpty)
        XCTAssertEqual(huodeRes.fallbackReason, .insufficientContextLift)

        // Positive case: strong context lift (+0.80 > 0.25) on peak day -> exact +1.0 bonus
        let posSlots: [ChineseTemporalPrior.CandidateSlot] = [
            .init(index: 0, text: "反响", plainPlace: 0, modelScore: p0Comp - 0.30),
            .init(index: 1, text: "返乡", plainPlace: 1, modelScore: p0Fest + 0.50), // lift = +0.80
        ]
        let posRes = prior.evaluate(slots: posSlots, context: "买好车票准备", modelVersion: "v2", date: cstDate("2026-02-17"))
        XCTAssertEqual(posRes.bonuses[1] ?? 0, 1.0, accuracy: 1e-9)
        XCTAssertNil(posRes.fallbackReason)

        // Counterexample 2: Empty & whitespace-only context -> .emptyContext
        for ctx in ["", " ", "\t\n"] {
            let r = prior.evaluate(slots: posSlots, context: ctx, modelVersion: "v2", date: cstDate("2026-02-17"))
            XCTAssertTrue(r.bonuses.isEmpty)
            XCTAssertEqual(r.fallbackReason, .emptyContext)
        }

        // Counterexample 3: plainPlace == 0 candidate MUST NEVER be boosted even in custom table
        let place0Table = ChineseTemporalPrior.Table(
            schemaVersion: 1, modelVersion: "v2", validFromEpochDay: 0, validThroughEpochDay: 8000,
            anchors: ["yuanxiao": prior.table.anchors["yuanxiao"]!],
            wordEvents: ["元宵": "yuanxiao"],
            emptyPriors: ["元宵": -10.0, "元霄": -11.0]
        )
        let place0Prior = ChineseTemporalPrior(table: place0Table)
        let place0Slots: [ChineseTemporalPrior.CandidateSlot] = [
            .init(index: 0, text: "元宵", plainPlace: 0, modelScore: -8.0),
            .init(index: 1, text: "元霄", plainPlace: 1, modelScore: -11.0),
        ]
        let p0Res = place0Prior.evaluate(slots: place0Slots, context: "迎接今年", modelVersion: "v2", date: cstDate("2026-03-03"))
        XCTAssertTrue(p0Res.bonuses.isEmpty, "plainPlace == 0 must NEVER receive temporal bonus")
        XCTAssertEqual(p0Res.fallbackReason, .noWhitelistCandidate)

        // Counterexample 4: L3 high-risk words (期中/报到/大雪/桂花/荔枝/祭祖/十一) are absent from bundledDefault
        for banned in ["期中", "报到", "大雪", "桂花", "荔枝", "祭祖", "十一", "春节", "月饼", "元旦"] {
            XCTAssertNil(prior.table.wordEvents[banned], "\(banned) must NOT be in S3b whitelist")
        }
    }

    // MARK: - 5. Model-Off, Non-Finite Scores, Candidate-Missing & Sentence Fallbacks

    func testModelOffAndCandidateMissingFallbacks() {
        let prior = ChineseTemporalPrior(table: .bundledDefault)
        let peak = cstDate("2026-02-16")

        // Model disabled / NaN / Inf score
        let nanSlots: [ChineseTemporalPrior.CandidateSlot] = [
            .init(index: 0, text: "出席", plainPlace: 0, modelScore: -10.0),
            .init(index: 1, text: "除夕", plainPlace: 1, modelScore: .nan),
        ]
        XCTAssertEqual(prior.evaluate(slots: nanSlots, context: "盼着", modelVersion: "v2", date: peak).fallbackReason, .modelUnavailable)

        // Disabled prior
        let disabledPrior = ChineseTemporalPrior(table: .bundledDefault, isEnabled: false)
        XCTAssertEqual(disabledPrior.evaluate(slots: nanSlots, context: "盼着", modelVersion: "v2", date: peak).fallbackReason, .disabled)

        // Missing competitor emptyPrior (e.g. unseen custom top-0 word)
        let missingCompSlots: [ChineseTemporalPrior.CandidateSlot] = [
            .init(index: 0, text: "未登录竞品词", plainPlace: 0, modelScore: -10.0),
            .init(index: 1, text: "除夕", plainPlace: 1, modelScore: -9.5),
        ]
        XCTAssertEqual(
            prior.evaluate(slots: missingCompSlots, context: "盼着", modelVersion: "v2", date: peak).fallbackReason,
            .missingCompetitorPrior
        )

        // Sentence composition must skip temporal prior
        let sentSlots: [ChineseTemporalPrior.CandidateSlot] = [
            .init(index: 0, text: "今年除夕回家", plainPlace: 0, isSentence: true, modelScore: -12.0),
            .init(index: 1, text: "除夕", plainPlace: 1, isSentence: false, modelScore: -10.0),
        ]
        XCTAssertEqual(
            prior.evaluate(slots: sentSlots, context: "盼着", modelVersion: "v2", date: peak).fallbackReason,
            .sentenceComposition
        )

        // Nine-key initials slot must never be boosted
        let initSlots: [ChineseTemporalPrior.CandidateSlot] = [
            .init(index: 0, text: "出席", plainPlace: 0, modelScore: -12.0),
            .init(index: 1, text: "除夕", plainPlace: 1, isInitials: true, modelScore: -9.0),
        ]
        XCTAssertTrue(prior.evaluate(slots: initSlots, context: "盼着", modelVersion: "v2", date: peak).bonuses.isEmpty)

        // Nil scores via RimeCandidate adapter (model off / timeout)
        let emptyRime = prior.evaluate(
            candidates: [], slots: ChineseCandidateRanking.Slots(),
            scores: nil, context: "盼着", modelVersion: "v2", date: peak
        )
        XCTAssertTrue(emptyRime.bonuses.isEmpty)
        XCTAssertEqual(emptyRime.fallbackReason, .modelUnavailable)
    }

    // MARK: - 6. ChineseCandidateRanking Additive Slot Integration

    func testChineseCandidateRankingTemporalSlotPromotesPlace1Only() {
        let slots = ChineseCandidateRanking.Slots(sentences: [], others: [0, 1, 2], initials: [])
        // Candidate 1 ("除夕") leads LM by +0.60, which loses to placePenalty=1.0 without temporal bonus
        let scores = [-10.0, -9.4, -14.0]
        let baseOrder = ChineseCandidateRanking.order(count: 3, sentences: 0..<0, slots: slots, scores: scores)
        XCTAssertEqual(baseOrder.first, 0)

        // Adding temporal bonus +1.0 on index 1 promotes index 1 cleanly without touching personal
        let boostedOrder = ChineseCandidateRanking.order(
            count: 3, sentences: 0..<0, slots: slots, scores: scores,
            personal: [:], temporal: [1: 1.0]
        )
        XCTAssertEqual(boostedOrder.first, 1)
    }

}

extension ChineseTemporalPriorTests {
    func testCombinationWithAbbreviationsAndPersonalFeedback() {
        func first(_ slots: ChineseCandidateRanking.Slots, personal: [Int: Double] = [:],
                   bonus: Double = 1) -> Int? {
            ChineseCandidateRanking.order(count: 2, sentences: 0..<0, slots: slots,
                                          scores: [-10, -9.6], personal: personal, temporal: [1: bonus]).first
        }
        var slots = ChineseCandidateRanking.Slots(others: [0, 1])
        XCTAssertEqual(first(slots), 1)
        XCTAssertEqual(first(slots, personal: [0: 0.6], bonus: 100), 0)
        XCTAssertEqual(first(slots, personal: [1: -0.1]), 0)
        slots.abbreviated = true
        XCTAssertEqual(first(slots), 0)
        XCTAssertEqual(first(slots, personal: [1: 0.2]), 1)
    }

    @MainActor func testTemporalSessionWithRealScoring() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["M4_MODEL_BUNDLE"], let data = env["VIME_RIME_DATA"] else {
            throw XCTSkip("Requires Rime and model bundles")
        }
        typealias Worker = JapaneseCandidateWorker
        let model = try ChineseLanguageModel(bundle: XCTUnwrap(Bundle(path: path)), preload: true)
        XCTAssertEqual(model.batch.manifestDigest, ChineseTemporalPrior.manifestDigest)
        let storage = Worker.LanguageModelStorage.shared
        Worker.modelQueue.sync { storage.useChinese(model) }
        defer { Worker.modelQueue.sync { storage.release() } }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = ChineseInputSession(engine: RimeEngine(data: URL(fileURLWithPath: data),
                                                             userDirectory: root, permitsLearning: false))
        // Zero-delay follow-ups race the next key and share the model counter.
        // Hold these constant when comparing calls made by ranking itself.
        session.schedulesPauseWork = false
        session.rankingWindow = 2
        session.sentMessageProvider = { nil }
        func settle() async throws {
            for _ in 0..<1000 {
                if session.candidatesAreCurrent { return }
                try await Task.sleep(for: .milliseconds(3))
            }
            XCTFail("Timed out waiting for candidates")
        }
        func run(_ keys: String, _ context: String, _ day: Date, _ enabled: Bool) async throws -> ([String], Int) {
            session.reset(preservingContext: false)
            try await settle()
            ChineseCandidateRanking.forgetPrefix()
            session.leftContextProvider = { context }
            session.temporalPriorDateProvider = { day }
            session.temporalPrior = enabled ? .bundled : nil
            let before = Worker.modelQueue.sync { model.batch.predictions }
            for key in keys {
                _ = session.type(String(key))
                try await settle()
            }
            return (session.candidatePresentations.map(\.text), Worker.modelQueue.sync { model.batch.predictions } - before)
        }
        let peak = cstDate("2026-02-16")
        for (keys, context, day) in [
            ("chuxi", "盼着", peak), ("chuxi", "盼着", cstDate("2026-03-01")),
            ("chuxi", "", peak), ("fanxiang", "获得", cstDate("2026-02-17")),
            ("cx", "盼着", peak), ("chux", "盼着", peak)
        ] {
            let base = try await run(keys, context, day, false)
            let active = try await run(keys, context, day, true)
            XCTAssertFalse(base.0.isEmpty)
            XCTAssertEqual(base.1, active.1, keys)
            if keys == "chuxi", !context.isEmpty, day == peak {
                XCTAssertGreaterThan(active.1, 0)
                XCTAssertEqual(base.0.first, "出席")
                XCTAssertEqual(active.0.first, "除夕")
                XCTAssertTrue(session.isTemporalLead)
                _ = session.space()
                try await settle()
                XCTAssertFalse(session.isTemporalLead)
            } else {
                XCTAssertEqual(base.0, active.0, keys)
                XCTAssertFalse(session.isTemporalLead)
            }
        }
        session.setChineseLanguageModel(false)
        let off = try await run("chuxi", "盼着", peak, true)
        XCTAssertEqual(off.1, 0)
        XCTAssertEqual(off.0.first, "出席")
    }
}

extension ChineseTemporalPriorTests {
    func testBundledScoresMatchRealDictionaryAndModel() throws {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["M4_MODEL_BUNDLE"], let data = env["VIME_RIME_DATA"] else {
            throw XCTSkip("Requires Rime and model bundles")
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let engine = RimeEngine(data: URL(fileURLWithPath: data), userDirectory: root, permitsLearning: false)
        let model = try ChineseLanguageModel(bundle: XCTUnwrap(Bundle(path: path)))
        let table = ChineseTemporalPrior.Table.bundledDefault
        XCTAssertEqual(Set(table.wordEvents.keys), Set(ChineseTemporalPrior.targets.values))
        for (keys, target) in ChineseTemporalPrior.targets.sorted(by: { $0.key < $1.key }) {
            _ = engine.sendAndWait(.clear)
            let candidates = engine.sendAndWait(.type(keys)).candidates
            let slots = ChineseCandidateRanking.slots(candidates, allows: { _ in true })
            let words = slots.all.map { candidates[$0].genuine }
            XCTAssertTrue(words.dropFirst().contains(target), keys)
            let scores = try model.scores(context: "", candidates: words)
            for (word, score) in zip(words, scores) {
                XCTAssertEqual(try XCTUnwrap(table.emptyPriors[word]), score, accuracy: 0.01, keys)
            }
        }
    }
}
