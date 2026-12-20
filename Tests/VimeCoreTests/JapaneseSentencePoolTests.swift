import Foundation
import KanaKanjiConverterModule
import XCTest
@testable import VimeCore

/// Whole-sentence paths that the mixed dictionary list drops may reach the
/// model (Docs/Research/Studies/JapaneseCandidateStudy.md), and learning one
/// phrase must not cost a phrase that shares its reading.
final class JapaneseSentencePoolTests: XCTestCase {
    typealias Engine = JapaneseCandidateEngine
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    func engine(_ directory: URL? = nil) -> Engine {
        let d = directory ?? root.appendingPathComponent(UUID().uuidString)
        return Engine(memoryDirectoryURL: d, learningEnabled: directory != nil,
                      userDictionary: JapaneseUserDictionaryStore(directory: d))
    }

    func kana(_ text: String) -> ComposingText {
        var c = ComposingText()
        c.insertAtCursorPosition(text, inputStyle: .direct)
        return c
    }

    func list(_ engine: Engine, _ reading: String) -> [CandidateSnapshot] {
        engine.reset()
        return engine.candidates(for: kana(reading), revision: 1, includeCorrections: false)
    }

    /// The model's candidates: the first 20 complete ones, as `rerankWithV6` takes them.
    func modelInput(_ values: [CandidateSnapshot]) -> [String] {
        var seen = Set<String>()
        return Array(values.filter { $0.fullConsumption && seen.insert($0.text).inserted }
            .map(\.text).prefix(JapaneseLanguageModelV6.azookeyLimit))
    }

    func testWholeSentencesReachTheModelList() {
        let e = engine()
        let values = list(e, "かぜをひく")
        XCTAssertFalse(e.wholeSentences.isEmpty)
        for sentence in e.wholeSentences {
            XCTAssertTrue(sentence.fullConsumption && sentence.exactReading, sentence.text)
        }
        let packed = JapaneseCandidateWorker.addingWholeSentences(e.wholeSentences, to: values)
        let before = modelInput(values), after = modelInput(packed)
        let kept = JapaneseLanguageModelV6.azookeyLimit - JapaneseCandidateWorker.wholeSentenceAdditions
        XCTAssertEqual(Array(after.prefix(min(kept, before.count))), Array(before.prefix(kept)), "The first 17 keep their places")
        XCTAssertLessThanOrEqual(Set(after).subtracting(before).count, JapaneseCandidateWorker.wholeSentenceAdditions)
        XCTAssertEqual(packed.filter { !$0.fullConsumption }.map(\.text), values.filter { !$0.fullConsumption }.map(\.text),
                       "Partial candidates keep their order")
        XCTAssertEqual(Set(packed.map(\.text)), Set(values.map(\.text)).union(after), "Nothing is lost")

        // Explicit clause scopes and resets keep no sentences.
        _ = e.candidates(for: kana("かぜをひく"), revision: 2, includeCorrections: false, conversionLength: 2)
        XCTAssertTrue(e.wholeSentences.isEmpty)
        _ = list(e, "かぜをひく"); e.reset()
        XCTAssertTrue(e.wholeSentences.isEmpty)
        XCTAssertEqual(JapaneseCandidateWorker.addingWholeSentences([], to: values).map(\.text), values.map(\.text))
    }

    /// Phrase learned, then a phrase with the same first reading and another
    /// continuation: reading, learned first clause, its count, other reading,
    /// other target, learned continuation.
    let continuations = [
        "あついほん 厚い 3 あついなつ 暑い夏 本", "かみをきる 髪を 3 かみをやぶる 紙を破る 切る",
        "かみをおる 紙を 3 かみをきる 髪を切る 折る", "はしをつかう 箸を 3 はしをわたる 橋を渡る 使う",
        "あめをなめる 飴を 3 あめがふる 雨が降る なめる", "かぜをひく 風邪を 3 かぜがふく 風が吹く ひく",
        "あついおちゃ 熱い 3 あついほん 厚い本 お茶", "あついなつ 暑い 3 あついおちゃ 熱いお茶 夏",
    ]

    /// Learns each phrase as two confirmed clauses, reloads, and returns per
    /// sample the model inputs for the learned and the other reading.
    func learnedLists(_ rows: [String]? = nil) throws -> [(sample: [String], learned: [CandidateSnapshot], other: [CandidateSnapshot],
                                    fresh: [CandidateSnapshot])] {
        try (rows ?? continuations).map { item in
            let p = item.components(separatedBy: " ")
            let n = try XCTUnwrap(Int(p[2]))
            let dir = root.appendingPathComponent(UUID().uuidString)
            var e = engine(dir)
            func packed(_ reading: String) -> [CandidateSnapshot] {
                let values = list(e, reading)
                return JapaneseCandidateWorker.addingWholeSentences(e.wholeSentences, to: values)
            }
            let fresh = packed(p[3])
            e.reset()
            let head = e.candidates(for: kana(p[0]), revision: 1, includeCorrections: false, conversionLength: n)
            let i = try XCTUnwrap(head.firstIndex { $0.text == p[1] && $0.consumedReadingCount == n }, item)
            select(e, head, i)
            let tail = e.candidates(for: head[i].remainingComposition, revision: 2, includeCorrections: false)
            select(e, tail, try XCTUnwrap(tail.firstIndex { $0.text == p[5] }, item))
            XCTAssertEqual(e.feedbackAccepted, 2, item)
            e.flushLearning()
            e = engine(dir)
            let learned = packed(p[0]), other = packed(p[3])
            return (p, learned, other, fresh)
        }
    }

    func select(_ engine: Engine, _ list: [CandidateSnapshot], _ index: Int) {
        let event = CandidateLearningFeedback(id: UUID(), kind: .explicitCandidate, rank: index,
                                              context: engine.committedContext, selectedAt: Date())
        engine.stageSelection(list[index], event: event)
        engine.resolveFeedback(event.id, accepted: true)
    }

    /// Without the model: the learned phrase leads, and a phrase that shares
    /// its reading but not its continuation stays a candidate the model sees
    /// whenever it was one before learning. (風が吹く is not one even then:
    /// azooKey ranks it 8th of its sentences, past the 3 added.)
    func testLearnedPhraseKeepsOtherContinuationsReachable() throws {
        var lost: [String] = []
        for (p, learned, other, fresh) in try learnedLists() + learnedLists(holdout) {
            XCTAssertEqual(learned.first?.text, p[1] + p[5], p.joined(separator: " "))
            if modelInput(fresh).contains(p[4]) && !modelInput(other).contains(p[4]) { lost.append(p[4]) }
        }
        XCTAssertEqual(lost, [], "Continuations that learning took away from the model")
    }

    /// Learning 箸 lifts every 箸で… sentence above 橋で待つ; the sentences
    /// added for the model start with other words first.
    func testAddedSentencesPreferWordsNotLearned() throws {
        let rows = try learnedLists(holdout).filter { ["橋で待つ", "花を生ける"].contains($0.sample[4]) }
        XCTAssertEqual(rows.count, 2)
        for (p, _, other, fresh) in rows {
            XCTAssertTrue(modelInput(fresh).contains(p[4]), p[4])
            XCTAssertTrue(modelInput(other).contains(p[4]), p[4])
        }
    }

    /// Unseen phrases (12-20): learned in parts, then both readings retyped.
    let holdout = [
        "きをつける 気を 2 きをきる 木を切る つける", "はなをかむ 鼻を 3 はなをいける 花を生ける かむ",
        "くもがでる 雲が 3 くもがながれる 雲が流れる でる", "こうえんをきく 講演を 5 こうえんをさんぽする 公園を散歩する きく",
        "きかいをつかう 機械を 4 きかいをのがす 機会を逃す つかう", "いしをなげる 石を 3 いしをつたえる 意思を伝える なげる",
        "はやくおきる 早く 3 はやくはしる 速く走る おきる", "ひをつける 火を 2 ひがのぼる 日が昇る つける",
        "はしでたべる 箸で 3 はしでまつ 橋で待つ たべる",
    ]

    /// A phrase learned in parts is a learned phrase once both content words
    /// are learned; one learned word in another phrase is not.
    func testLearnedPhraseNeedsEveryContentWord() throws {
        let dir = root.appendingPathComponent(UUID().uuidString)
        var e = engine(dir)
        e.reset()
        let head = e.candidates(for: kana("はしをつかう"), revision: 1, includeCorrections: false, conversionLength: 3)
        let i = try XCTUnwrap(head.firstIndex { $0.text == "箸を" && $0.consumedReadingCount == 3 })
        select(e, head, i)
        let tail = e.candidates(for: head[i].remainingComposition, revision: 2, includeCorrections: false)
        select(e, tail, try XCTUnwrap(tail.firstIndex { $0.text == "使う" }))
        e.flushLearning()
        e = engine(dir)
        let learned = try XCTUnwrap(list(e, "はしをつかう").first)
        XCTAssertEqual(learned.text, "箸を使う")
        XCTAssertTrue(JapaneseCandidateWorker.isLearnedPhrase(learned))
        let other = list(e, "はしをわたる")
        XCTAssertFalse(other.contains { $0.text.hasSuffix("渡る") && JapaneseCandidateWorker.isLearnedPhrase($0) },
                       "One learned word does not make a learned phrase")
        XCTAssertFalse(list(engine(), "はしをつかう").contains(where: JapaneseCandidateWorker.isLearnedPhrase), "Nothing learned")
    }

    /// With the model (12-18 offline: learned 8/8 top-5, other 7/8 top-5).
    func testModelRanksLearnedAndOtherContinuations() throws {
        guard let path = ProcessInfo.processInfo.environment["M4_MODEL_BUNDLE"] else {
            throw XCTSkip("Set M4_MODEL_BUNDLE to the model resource bundle")
        }
        let model = try JapaneseLanguageModelV6(bundle: XCTUnwrap(Bundle(path: path)))
        func rank(_ values: [CandidateSnapshot], _ reading: String, _ target: String) throws -> Int {
            let ranked = try XCTUnwrap(JapaneseCandidateWorker.rerankWithV6(
                values, reading: reading, context: "", continuity: nil, model: model, cancelled: { false }))
            return (ranked.firstIndex { $0.text == target } ?? 99) + 1
        }
        var learnedFirst = 0, otherTop5 = 0
        for (p, learned, other, _) in try learnedLists(continuations) {
            if try rank(learned, p[0], p[1] + p[5]) == 1 { learnedFirst += 1 }
            if try rank(other, p[3], p[4]) <= 5 { otherTop5 += 1 }
        }
        XCTAssertEqual(learnedFirst, continuations.count, "Learned phrases lead after the model")
        XCTAssertGreaterThanOrEqual(otherTop5, continuations.count - 1, "Other continuations in the model's top five")
        // Unseen phrases: every learned phrase leads, and every other
        // continuation keeps the top five.
        var heldFirst = 0, heldOther = 0
        for (p, learned, other, _) in try learnedLists(holdout) {
            if try rank(learned, p[0], p[1] + p[5]) == 1 { heldFirst += 1 }
            if try rank(other, p[3], p[4]) <= 5 { heldOther += 1 }
        }
        XCTAssertEqual(heldFirst, holdout.count, "Unseen learned phrases lead after the model")
        XCTAssertEqual(heldOther, holdout.count, "Unseen other continuations in the model's top five")
    }
}
