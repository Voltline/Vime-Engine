import Foundation
import XCTest
@_spi(Personalization) @testable import VimeCore

final class ChineseSemanticTests: XCTestCase {
    static let fingerprint = Data((0..<16).map(UInt8.init))

    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: url) }
        return url
    }

    /// A table in the shipped layout holding `rows`.
    static func table(_ rows: [String: [Float]], fingerprint: Data = fingerprint) -> Data {
        let words = rows.keys.sorted { ChineseSemanticTable.hash($0) < ChineseSemanticTable.hash($1) }
        var out = Data("VSEM".utf8)
        func put<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.littleEndian) { out.append(contentsOf: $0) } }
        put(UInt32(1)); put(UInt32(words.count)); put(UInt16(64)); out.append(contentsOf: [2, 0])
        out.append(fingerprint)
        let rowOffset = 64 + 8 * words.count
        put(UInt64(64)); put(UInt64(rowOffset)); put(UInt64(rowOffset + 68 * words.count))
        out.append(Data(count: 64 - out.count))
        for w in words { put(ChineseSemanticTable.hash(w)) }
        for w in words {
            let v = rows[w]!
            let scale = max(v.map(abs).max()!, 1e-6) / 127
            put(scale.bitPattern)
            out.append(contentsOf: v.map { UInt8(bitPattern: Int8(($0 / scale).rounded())) })
        }
        return out
    }

    static func axis(_ i: Int, _ value: Float = 1) -> [Float] {
        var v = [Float](repeating: 0, count: 64)
        v[i] = value
        return v
    }

    func testTableLooksUpAndRefusesOtherModelsOrDamage() throws {
        let root = try directory()
        let url = root.appendingPathComponent("t.bin")
        var rows = [String: [Float]]()
        for i in 0..<300 { rows["词\(i)"] = Self.axis(i % 64, Float(i % 7) + 1) }
        rows["早餐"] = (0..<64).map { Float($0 - 32) / 32 }
        let data = Self.table(rows)
        try data.write(to: url)
        let table = try XCTUnwrap(ChineseSemanticTable(url: url, expected: Self.fingerprint))
        XCTAssertEqual(table.count, 301)
        for (word, v) in rows {
            let got = try XCTUnwrap(table.vector(word), word)
            for j in 0..<64 { XCTAssertEqual(got[j], v[j], accuracy: 0.01) }
        }
        XCTAssertNil(table.vector("午饭"))
        XCTAssertNil(ChineseSemanticTable(url: url, expected: Data(count: 16)))
        try data.dropLast().write(to: url)
        XCTAssertNil(ChineseSemanticTable(url: url, expected: Self.fingerprint))
        var other = data
        other[4] = 2
        try other.write(to: url)
        XCTAssertNil(ChineseSemanticTable(url: url, expected: Self.fingerprint))
    }

    /// The shipped table, when the resources are at hand: it matches the
    /// shipped model and holds the research vocabulary.
    func testShippedTableMatchesShippedModel() throws {
        guard let path = ProcessInfo.processInfo.environment["M4_MODEL_BUNDLE"],
              FileManager.default.fileExists(atPath: path + "/VimeSemanticZh.bin") else {
            throw XCTSkip("Set M4_MODEL_BUNDLE to resources with VimeSemanticZh.bin")
        }
        let bundle = try XCTUnwrap(Bundle(path: path))
        let table = try XCTUnwrap(ChineseSemanticTable.bundled(bundle))
        XCTAssertEqual(table.count, 23_293)
        let v = try XCTUnwrap(table.vector("早餐"))
        XCTAssertEqual(sqrt(v.reduce(0) { $0 + $1 * $1 }), 1, accuracy: 0.02)
    }

    func testProfileIsTheEqualWeightSumWithinADay() throws {
        var p = ChineseSemanticProfile(fingerprint: Self.fingerprint, day: 100)
        for i in 0..<7 { p.learn(Self.axis(i, 3), day: 100) }
        XCTAssertNil(p.direction(day: 100), "fewer than eight words is a cold start")
        p.learn(Self.axis(7), day: 100)
        let d = try XCTUnwrap(p.direction(day: 100))
        for i in 0..<8 { XCTAssertEqual(d[i], 1 / sqrt(8), accuracy: 1e-5) }
        XCTAssertEqual(d[8], 0)
        // The next day the same direction is the past, fading slowly.
        let next = try XCTUnwrap(p.direction(day: 101))
        for i in 0..<64 { XCTAssertEqual(next[i], d[i], accuracy: 1e-5) }
    }

    func testOneDayOfATopicCannotOutweighTheRest() throws {
        var p = ChineseSemanticProfile(fingerprint: Self.fingerprint, day: 0)
        // Ten ordinary days on axis 0, then one day with 200 words on axis 1.
        for day in 0..<10 { for _ in 0..<8 { p.learn(Self.axis(0), day: day) } }
        for _ in 0..<200 { p.learn(Self.axis(1), day: 10) }
        let today = try XCTUnwrap(p.direction(day: 10))
        XCTAssertGreaterThan(today[0], today[1], "the day counts once, whatever its size")
        let later = try XCTUnwrap(p.direction(day: 11))
        XCTAssertGreaterThan(later[0], 2 * later[1])
    }

    func testInterestSwitchTakesOverAndOldEvidenceFades() throws {
        var p = ChineseSemanticProfile(fingerprint: Self.fingerprint, day: 0)
        for day in 0..<5 { for _ in 0..<8 { p.learn(Self.axis(0), day: day) } }
        for day in 5..<20 { for _ in 0..<8 { p.learn(Self.axis(1), day: day) } }
        let d = try XCTUnwrap(p.direction(day: 20))
        XCTAssertGreaterThan(d[1], 2 * d[0])
        // Months without use: the evidence fades away and the profile goes
        // quiet until the user types again.
        XCTAssertNotNil(p.direction(day: 60))
        XCTAssertNil(p.direction(day: 400))
    }

    func testProfileStoresNoWordsAndResetsOnOtherTables() throws {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        var p = ChineseSemanticProfileStore.load(from: defaults, fingerprint: Self.fingerprint, day: 3)
        for i in 0..<8 { p.learn(Self.axis(i), day: 3) }
        ChineseSemanticProfileStore.save(p, to: defaults)
        let stored = try XCTUnwrap(defaults.data(forKey: ChineseSemanticProfileStore.key))
        XCTAssertFalse(String(decoding: stored, as: UTF8.self).contains("词"))
        XCTAssertEqual(ChineseSemanticProfileStore.load(from: defaults, fingerprint: Self.fingerprint, day: 3), p)
        XCTAssertTrue(ChineseSemanticProfileStore.load(from: defaults, fingerprint: Data(count: 16), day: 3).isEmpty)
    }

    @MainActor func testInterestLearnsOnceADayResetsWithLearningAndClearsAlone() throws {
        let root = try directory()
        let defaults = UserDefaults(suiteName: root.lastPathComponent)!
        let url = root.appendingPathComponent("t.bin")
        var rows = [String: [Float]]()
        for i in 0..<10 { rows["词语\(["一", "二", "三", "四", "五", "六", "七", "八", "九", "十"][i])"] = Self.axis(i) }
        try Self.table(rows).write(to: url)
        let saved = ChinesePersonalization.tableProvider
        ChinesePersonalization.tableProvider = { ChineseSemanticTable(url: url, expected: Self.fingerprint) }
        defer { ChinesePersonalization.tableProvider = saved }
        func open(_ reset: String, semantic: Bool = true) -> ChinesePersonalization {
            ChinesePersonalization(options: .init(spelling: false, corrections: false, semantic: semantic,
                                              resetID: reset,
                                              semanticClearID: defaults.string(forKey: ChineseInputSession.semanticClearKey)),
                               defaults: defaults, directory: root, field: { "field" })
        }
        let t = open("a")
        for word in rows.keys.sorted().prefix(7) { t.learnSemantic(word, day: 5); t.learnSemantic(word, day: 5) }
        t.learnSemantic("不在表里", day: 5)
        t.learnSemantic("词语一a", day: 5)
        XCTAssertNil(t.semanticDirection(day: 5), "repeats, unknown and mixed words add nothing")
        t.learnSemantic(rows.keys.sorted()[7], day: 5)
        XCTAssertNotNil(t.semanticDirection(day: 5))
        XCTAssertNotNil(open("a").semanticDirection(day: 5), "kept across launches")
        XCTAssertNil(open("a", semantic: false).semanticDirection(day: 5), "off: no profile used")
        t.field = { nil }
        XCTAssertNil(t.semanticDirection(day: 5), "no profile in secure or excluded fields")
        XCTAssertNil(open("b").semanticDirection(day: 5), "a learning reset clears it")
        let c = open("b")
        for word in rows.keys.sorted().prefix(8) { c.learnSemantic(word, day: 6) }
        XCTAssertNotNil(open("b").semanticDirection(day: 6))
        defaults.set(Data([1, 2, 3]), forKey: "m8.active.forms.v1")
        // A keyboard still holding the profile saves it again on its next word;
        // reopened with the new clear request, it drops it.
        let running = open("b")
        ChineseInputSession.clearSemanticProfile(in: defaults)
        running.learnSemantic(rows.keys.sorted()[9], day: 6)
        XCTAssertNil(running.semanticDirection(day: 6))
        XCTAssertNil(open("b").semanticDirection(day: 6))
        XCTAssertEqual(defaults.data(forKey: "m8.active.forms.v1"), Data([1, 2, 3]), "other learning stays")
    }

    func testNominationKeepsTheFirstFourAndOnlyReachesPastEighth() throws {
        let texts = ["你好", "你会", "那哈", "年后", "内含", "南海", "宁海", "怒吼", "女孩", "能好", "农户", "你", "暖和", "女孩"]
        let candidates = texts.map { RimeCandidate(text: $0, comment: nil) }
        let rime = Array(candidates.indices)
        let vectors: [String: [Float]] = ["暖和": Self.axis(0), "农户": Self.axis(1), "南海": Self.axis(0, 2),
                                          "女孩": Self.axis(0, 0.9)]
        let profile = Self.axis(0)
        // The model put 怒吼 fifth; 南海 (rime 6th) is closer but too early.
        let order = [1, 0, 2, 3, 7, 4, 5, 6, 8, 9, 10, 11, 12, 13]
        let n = try XCTUnwrap(ChineseSemanticNomination.nominee(
            candidates: candidates, rimeOrder: rime, order: order, profile: profile,
            vector: { vectors[$0] }, allows: { _ in true }))
        XCTAssertEqual(n, .init(candidate: 12, fifth: 7))
        let placed = ChineseSemanticNomination.placing(n, in: order)
        XCTAssertEqual(Array(placed.prefix(5)), [1, 0, 2, 3, 12])
        XCTAssertEqual(placed.count, order.count)
        XCTAssertEqual(Set(placed), Set(order))
        // Blocked words, and a nominee already in the first five, give nothing.
        XCTAssertEqual(ChineseSemanticNomination.nominee(
            candidates: candidates, rimeOrder: rime, order: order, profile: profile,
            vector: { vectors[$0] }, allows: { $0 != "暖和" })?.candidate, 8)
        XCTAssertNil(ChineseSemanticNomination.nominee(
            candidates: candidates, rimeOrder: rime, order: [12, 1, 0, 2, 3, 7], profile: profile,
            vector: { vectors[$0] }, allows: { _ in true }))
        XCTAssertNil(ChineseSemanticNomination.nominee(
            candidates: candidates, rimeOrder: rime, order: [1, 0, 2, 3], profile: profile,
            vector: { vectors[$0] }, allows: { _ in true }))
    }

    func testPairCheckNeedsMoreThanThePlacePenalty() {
        XCTAssertFalse(ChineseSemanticNomination.accepts([-10, -9]))
        XCTAssertTrue(ChineseSemanticNomination.accepts([-10, -8.99]))
        XCTAssertFalse(ChineseSemanticNomination.accepts([-10, .nan]))
        XCTAssertFalse(ChineseSemanticNomination.accepts([-10]))
    }
}

extension ChineseSemanticTests {
    @MainActor func testActiveProfileCannotOutliveClearOrRewriteFreshLearning() throws {
        let root = try directory()
        let defaults = try XCTUnwrap(UserDefaults(suiteName: root.lastPathComponent))
        defer { defaults.removePersistentDomain(forName: root.lastPathComponent) }
        let url = root.appendingPathComponent("sample.bin")
        let words = ["早餐", "花茶", "面包", "牛奶", "饼干", "布丁", "酸奶", "奶酪", "蛋糕"]
        try Self.table(Dictionary(uniqueKeysWithValues: words.map { ($0, Self.axis(0)) })).write(to: url)
        let previous = ChinesePersonalization.tableProvider
        ChinesePersonalization.tableProvider = { ChineseSemanticTable(url: url, expected: Self.fingerprint) }
        defer { ChinesePersonalization.tableProvider = previous }
        let requests = KeyboardLearningResetRequests(defaults: defaults)
        func open() -> ChinesePersonalization {
            ChinesePersonalization(options: .init(spelling: false, corrections: false, semantic: true,
                resetID: requests.chineseAndGlobalID, semanticClearID: defaults.string(forKey: ChineseInputSession.semanticClearKey)),
                defaults: defaults, directory: root, field: { "field" })
        }
        let initial = open()
        for word in words.prefix(8) { initial.learnSemantic(word, day: 10) }
        XCTAssertNotNil(initial.semanticDirection(day: 10))
        ChineseInputSession.clearSemanticProfile(in: defaults)
        XCTAssertNil(initial.semanticDirection(day: 10))
        let old = open()
        for word in words.prefix(8) { old.learnSemantic(word, day: 11) }
        XCTAssertNotNil(old.semanticDirection(day: 11))
        requests.request()
        XCTAssertNil(old.semanticDirection(day: 11))
        let fresh = open()
        fresh.learnSemantic(words[0], day: 11)
        let saved = try XCTUnwrap(defaults.data(forKey: ChineseSemanticProfileStore.key))
        old.learnSemantic(words[8], day: 11)
        XCTAssertEqual(defaults.data(forKey: ChineseSemanticProfileStore.key), saved)
        XCTAssertNil(open().semanticDirection(day: 11))
    }
}

extension ChineseSemanticTests {
    @MainActor func testInterleavedSessionsKeepBothLearningUpdates() throws {
        let root = try directory()
        let prefs = try XCTUnwrap(UserDefaults(suiteName: root.lastPathComponent))
        defer { prefs.removePersistentDomain(forName: root.lastPathComponent) }
        let url = root.appendingPathComponent("table.bin")
        let words = ["早餐", "花茶", "面包", "牛奶", "饼干", "布丁", "酸奶", "奶酪"]
        try Self.table(Dictionary(uniqueKeysWithValues: words.map { ($0, Self.axis(0)) })).write(to: url)
        let previous = ChinesePersonalization.tableProvider
        ChinesePersonalization.tableProvider = { ChineseSemanticTable(url: url, expected: Self.fingerprint) }
        defer { ChinesePersonalization.tableProvider = previous }
        func open() -> ChinesePersonalization {
            ChinesePersonalization(options: .init(spelling: true, corrections: false, semantic: true, resetID: "a"),
                defaults: prefs, directory: root, field: { "field" })
        }
        let first = open(), second = open()
        let day = ChineseSemanticProfile.dayNumber()
        let features = try XCTUnwrap(ChineseSpellingFeatures(letters: "nh", preedit: "n h"))
        for (i, word) in words.enumerated() {
            let session = i.isMultiple(of: 2) ? first : second
            session.learnSemantic(word, day: day)
            if i < 4 { session.kept(features, day: Double(day)) }
        }
        let saved = open()
        XCTAssertEqual(saved.semanticProfile?.words, 8)
        XCTAssertNotNil(saved.semanticDirection(day: day))
        XCTAssertTrue(saved.findsMore(features, day: Double(day)))
    }

    func testProfileRejectsInconsistentSnapshots() throws {
        let root = try directory()
        let prefs = try XCTUnwrap(UserDefaults(suiteName: root.lastPathComponent))
        defer { prefs.removePersistentDomain(forName: root.lastPathComponent) }
        var profile = ChineseSemanticProfile(fingerprint: Self.fingerprint, day: 3)
        profile.learn(Self.axis(0), day: 3)
        let data = try JSONEncoder().encode(profile)
        var changes: [String: Any] = ["past": [0], "today": [], "pastWeight": -1, "words": 0, "todayCount": -1]
        changes["day"] = Int.min
        for (key, value) in changes {
            var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            object[key] = value
            prefs.set(try JSONSerialization.data(withJSONObject: object), forKey: ChineseSemanticProfileStore.key)
            let loaded = ChineseSemanticProfileStore.load(from: prefs, fingerprint: Self.fingerprint, day: 5)
            XCTAssertNil(ChineseSemanticProfileStore.loadForUpdate(from: prefs, fingerprint: Self.fingerprint, day: 5))
            XCTAssertTrue(loaded.isEmpty, key)
            XCTAssertEqual(loaded.day, 5, key)
        }
    }

    func testUnusableDirectionDoesNotAgeOrIncrementProfile() {
        var profile = ChineseSemanticProfile(fingerprint: Self.fingerprint, day: 3)
        profile.learn(Self.axis(0), day: 3)
        let before = profile
        for value: Float in [0, .infinity, .greatestFiniteMagnitude] {
            profile.learn(Self.axis(0, value), day: 4)
            XCTAssertTrue(profile == before)
        }
    }
}

extension ChineseSemanticTests {
    func testTableRejectsUnreadableOffsetsAndInvalidScales() throws {
        let url = try directory().appendingPathComponent("t.bin")
        let original = Self.table(["早餐": Self.axis(0)])
        for offset in [32, 40, 48] {
            var data = original
            data[offset + 7] = 0xff
            try data.write(to: url, options: .atomic)
            XCTAssertNil(ChineseSemanticTable(url: url, expected: Self.fingerprint))
        }
        for scale: Float in [.nan, .infinity, -1, 0, .greatestFiniteMagnitude] {
            var data = original
            withUnsafeBytes(of: scale.bitPattern.littleEndian) { data.replaceSubrange(72..<76, with: $0) }
            try data.write(to: url, options: .atomic)
            let table = try XCTUnwrap(ChineseSemanticTable(url: url, expected: Self.fingerprint))
            XCTAssertNil(table.vector("早餐"))
        }
    }
}
