import Foundation
import KanaKanjiConverterModule
import XCTest

@testable import VimeCore

final class JapaneseStudy: XCTestCase {
  typealias Engine = JapaneseCandidateEngine
  typealias List = [CandidateSnapshot]
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  var rows: [String] = []
  let env = ProcessInfo.processInfo.environment
  override func tearDownWithError() throws {
    try rows.joined(separator: "\n").write(
      toFile: XCTUnwrap(env["STUDY_OUT"]), atomically: true, encoding: .utf8)
    try FileManager.default.removeItem(at: root)
  }
  func record(_ items: Any...) {
    rows.append(items.map { String(describing: $0) }.joined(separator: "\t"))
  }
  func engine(_ directory: URL? = nil) -> Engine {
    let d = directory ?? root.appendingPathComponent(UUID().uuidString)
    return Engine(
      memoryDirectoryURL: d, learningEnabled: directory != nil,
      userDictionary: JapaneseUserDictionaryStore(directory: d))
  }
  func kana(_ s: String) -> ComposingText {
    var c = ComposingText()
    c.insertAtCursorPosition(s, inputStyle: .direct)
    return c
  }
  func rank(_ a: List, _ target: String) -> Int { (a.firstIndex { $0.text == target } ?? -1) + 1 }
  func select(_ engine: Engine, _ list: List, _ index: Int, accepted: Bool) {
    let event = CandidateLearningFeedback(
      id: UUID(), kind: .explicitCandidate, rank: index, context: engine.committedContext,
      selectedAt: Date())
    engine.stageSelection(list[index], event: event)
    engine.resolveFeedback(event.id, accepted: accepted)
  }
  func simple(_ engine: Engine, _ key: String) -> List {
    engine.reset()
    return engine.candidates(for: kana(key), revision: 1, includeCorrections: false)
  }
  let pairs = [
    "あついほん 厚い本",
    "あついおちゃ 熱いお茶",
    "あついなつ 暑い夏",
    "かみをきる 髪を切る",
    "かみをおる 紙を折る",
    "はしをわたる 橋を渡る",
    "はしをつかう 箸を使う",
    "ふくをきる 服を着る",
    "しゃしんをとる 写真を撮る",
    "せきをとる 席を取る",
    "あめがふる 雨が降る",
    "あめをなめる 飴をなめる",
    "じしょをひく 辞書を引く",
    "かぜをひく 風邪をひく",
    "みずをのむ 水を飲む",
    "ほんをよむ 本を読む",
    "でんしゃにのる 電車に乗る",
    "はなをかざる 花を飾る",
    "くつをはく 靴を履く",
    "ぱんをやく パンを焼く",
    "あついこーと 厚いコート", "あついこーひー 熱いコーヒー", "あついひ 暑い日", "はなをさかせる 花を咲かせる",
    "はなをかむ 鼻をかむ", "かみをとかす 髪をとかす", "かみをやぶる 紙を破る", "かさをさす 傘を差す",
    "えをかく 絵を描く", "じをかく 字を書く", "てがみをかく 手紙を書く", "ほんをかう 本を買う",
    "いぬをかう 犬を飼う", "くつをかう 靴を買う", "ふくをかう 服を買う", "はしをもつ 箸を持つ",
    "あめがやむ 雨がやむ", "うたをうたう 歌を歌う", "でんきをつける 電気をつける", "ごはんをたべる ご飯を食べる",
  ]
  // Restrict scoring only. Partial candidates keep their positions, and the
  // unscored suffix stays available in the expanded panel.
  func budget(_ list: List) -> (List, List) {
    let slots = list.indices.filter { list[$0].fullConsumption }
    guard slots.count > 8 else { return (list, []) }
    let end = slots[7] + 1
    return (Array(list.prefix(end)), Array(list.dropFirst(end)))
  }
  func testPool() throws {
    let e = engine()
    let model = try JapaneseLanguageModelV6(
      bundle: XCTUnwrap(Bundle(path: XCTUnwrap(env["M4_MODEL_BUNDLE"]))))
    e.converter.wholeSentenceLimit = JapaneseLanguageModelV6.azookeyLimit
    func score(_ a: List, _ reading: String) throws -> List {
      try XCTUnwrap(
        JapaneseCandidateWorker.rerankWithV6(
          a, reading: reading, context: "", continuity: nil, model: model, cancelled: { false }))
    }
    for (i, pair) in pairs.enumerated() {
      let parts = pair.components(separatedBy: " ")
      let key = parts[0]
      let target = parts[1]
      let a = simple(e, key)
      let more = e.wholeSentences.filter {
        $0.fullConsumption && $0.exactReading
          && !Engine.isMalformedSurface($0.text, reading: $0.queryReading)
      }
      let b = e.rank(e.currentPool + more, query: kana(key), katakana: false)
      let baseline = try score(a, key)
      // Keep the dictionary order for the normal strip. Only feed unseen
      // complete paths into the existing model budget on an isolated copy.
      let (packed, extra) = pack(a, more)
      let wide = try score(packed, key)
      let natural = try score(b, key)
      let (small, tail) = budget(a)
      let (mix, remainder) = budget(pack(a, more, compact: true).0)
      let short = try score(small, key) + tail
      let compact = try score(mix, key) + remainder
      let capped = try score(pack(a, more, capped: true).0, key)
      record(
        "pool", i, rank(a, target), rank(b, target), rank(baseline, target), rank(natural, target),
        rank(wide, target), rank(more, target), extra.count,
        baseline.first?.text == wide.first?.text ? 0 : 1, rank(capped, target), rank(short, target),
        rank(compact, target))
    }
  }
  func testLearning() throws {
    let model = try JapaneseLanguageModelV6(
      bundle: XCTUnwrap(Bundle(path: XCTUnwrap(env["M4_MODEL_BUNDLE"]))))
    func modelRank(_ x: Engine, _ key: String, _ target: String) throws -> [Int] {
      x.converter.wholeSentenceLimit = JapaneseLanguageModelV6.azookeyLimit
      let a = simple(x, key)
      let more = x.wholeSentences.filter {
        $0.fullConsumption && $0.exactReading
          && !Engine.isMalformedSurface($0.text, reading: $0.queryReading)
      }
      return try [a, pack(a, more, capped: true).0, pack(a, more).0].map { list in
        let ranked = try XCTUnwrap(
          JapaneseCandidateWorker.rerankWithV6(
            list, reading: key, context: "", continuity: nil, model: model, cancelled: { false }))
        return rank(ranked, target)
      }
    }
    let cuts = [
      "きょうはいしゃにいく 今日 3 きょうははれる 今日は", "きょうはいしゃにいく 今日は 4 きょうあう 今日", "ここではきものをぬぐ ここで 3 ここではしる ここでは",
      "ここではきものをぬぐ ここでは 4 ここでまつ ここで", "にわにはにわとりがいる 庭には 4 にわをみる 庭", "にわにはにわとりがいる 庭 2 にわにはながさく 庭に",
    ]
    let phrases = [
      "あついほん 厚い 3 あついなつ 暑い夏 本", "かみをきる 髪を 3 かみをやぶる 紙を破る 切る", "かみをおる 紙を 3 かみをきる 髪を切る 折る",
      "はしをつかう 箸を 3 はしをわたる 橋を渡る 使う", "あめをなめる 飴を 3 あめがふる 雨が降る なめる", "かぜをひく 風邪を 3 かぜがふく 風が吹く ひく",
      "あついおちゃ 熱い 3 あついほん 厚い本 お茶", "あついなつ 暑い 3 あついおちゃ 熱いお茶 夏",
    ]
    for (i, item) in (cuts + phrases).enumerated() {
      let p = item.components(separatedBy: " ")
      let n = try XCTUnwrap(Int(p[2]))
      let target = p[1] + (p.count == 6 ? p[5] : "")
      for accepted in [false, true] {
        let dir = root.appendingPathComponent(UUID().uuidString)
        var e = engine(dir)
        let before = simple(e, p[0])
        let other = simple(e, p[3])
        e.reset()
        let b = e.candidates(
          for: kana(p[0]), revision: 2, includeCorrections: false, conversionLength: n)
        let j = try XCTUnwrap(b.firstIndex { $0.text == p[1] && $0.consumedReadingCount == n })
        select(e, b, j, accepted: accepted)
        if p.count == 6 {
          let tail = e.candidates(
            for: b[j].remainingComposition, revision: 3, includeCorrections: false)
          select(e, tail, try XCTUnwrap(tail.firstIndex { $0.text == p[5] }), accepted: accepted)
        }
        XCTAssertEqual(e.feedbackAccepted, accepted ? (p.count == 6 ? 2 : 1) : 0)
        let immediate = simple(e, p[0])
        e.flushLearning()
        e = engine(dir)
        let reloaded = simple(e, p[0])
        let cross = simple(e, p[3])
        if accepted {
          for native in [true, false] {
            let isolated = root.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: isolated, withIntermediateDirectories: true)
            for file in try FileManager.default.contentsOfDirectory(
              at: dir, includingPropertiesForKeys: nil)
            where native != file.lastPathComponent.hasPrefix("VimeSelectionFrequency") {
              try FileManager.default.copyItem(
                at: file, to: isolated.appendingPathComponent(file.lastPathComponent))
            }
            let x = engine(isolated)
            let trained = simple(x, p[0])
            let transfer = simple(x, p[3])
            record(
              native ? "native" : "preference", i, rank(trained, target), rank(transfer, p[4]),
              other.first?.text == transfer.first?.text ? 0 : 1)
          }
        }
        if p.count == 6 {
          let trained = try modelRank(e, p[0], target)
          let transferred = try modelRank(e, p[3], p[4])
          record(
            "context", i, accepted ? 1 : 0, trained[0], trained[1], trained[2], transferred[0],
            transferred[1], transferred[2])
        }
        if p.count == 5 && accepted {
          let firstSameBoundary = reloaded.firstIndex {
            $0.consumedReadingCount == n && $0.lexical && !$0.isPrediction
          }
          var byLength = reloaded
          if let index = firstSameBoundary, index > 1 {
            let selected = byLength.remove(at: index)
            byLength.insert(selected, at: 1)
          }
          record("length", i, rank(reloaded, target), rank(byLength, target))
        }
        // Counterfactual: promote the chosen prefix to position two
        // only after a confirmed, identical full reading and boundary.
        var sticky = reloaded
        if accepted && p.count == 5,
          let k = sticky.firstIndex(where: { $0.text == target && $0.consumedReadingCount == n }),
          k > 1
        {
          let selected = sticky.remove(at: k)
          sticky.insert(selected, at: 1)
        }
        record(
          i < cuts.count ? "cut" : "word", i, accepted ? 1 : 0, rank(before, target),
          rank(immediate, target), rank(reloaded, target), rank(sticky, target), rank(other, p[4]),
          rank(cross, p[4]), other.first?.text == cross.first?.text ? 0 : 1,
          rank(sticky, reloaded[1].text))
      }
    }
  }
  func testMobile() {
    let inputs = [
      "tenki 天気", "ashita 明日", "arigatou ありがとう", "densha 電車", "gakkou 学校", "shashin 写真", "sushi 寿司",
      "sakura 桜", "konnichiha こんにちは", "kaban 鞄", "tamago 卵", "jitensha 自転車", "hon 本", "kaeru 帰る",
      "oyasumi おやすみ", "kasa 傘", "bentou 弁当", "kippu 切符", "ryokou 旅行", "chizu 地図",
      "tenkiu 天気", "asita 明日", "arigatpu ありがとう", "densya 電車", "gakou 学校", "syashin 写真", "susi 寿司",
      "sakjra 桜", "konnitiha こんにちは", "kavan 鞄", "tamagi 卵", "jitensya 自転車", "hom 本", "kaery 帰る",
      "oyasumiu おやすみ", "kaza 傘", "bentouu 弁当", "kipu 切符", "ryokpu 旅行", "tizu 地図",
    ]
    let engines = [engine(), engine(), engine()]
    engines[2].options.requireJapanesePrediction = .disabled
    for (i, pair) in inputs.enumerated() {
      engines.forEach { $0.reset() }
      let parts = pair.components(separatedBy: " ")
      let target = parts[1]
      var c = ComposingText()
      for (k, key) in parts[0].enumerated() {
        RomajiConverter.insert(String(key), into: &c)
        let query = PreeditPresentation.endsWithPendingN(c) ? PreeditPresentation.finalized(c) : c
        let sets = engines.enumerated().map {
          $0.element.candidates(for: query, revision: k + 1, includeCorrections: $0.offset != 0)
        }
        let a = sets[0]
        let b = sets[1]
        let d = sets[2]
        record(
          "key", i, k + 1, k + 1 == parts[0].count ? 1 : 0, rank(a, target), rank(b, target),
          rank(d, target), a.first?.text == b.first?.text ? 0 : 1,
          b.first?.text == d.first?.text ? 0 : 1, b.first?.isPrediction == true ? 1 : 0,
          b.prefix(5).contains { $0.correction != nil } ? 1 : 0)
      }
    }
  }
  func pack(_ a: List, _ more: List, capped: Bool = false, compact: Bool = false) -> (List, List) {
    let keep = capped ? JapaneseLanguageModelV6.azookeyLimit - 3 : 5
    var seen = Set(a.filter { $0.fullConsumption }.prefix(keep).map { $0.text })
    let extra = Array(
      more.filter { seen.insert($0.text).inserted }.prefix((capped || compact) ? 3 : more.count))
    var packed = a
    if let last = a.indices.filter({ a[$0].fullConsumption }).prefix(keep).last {
      let added = Set(extra.map { $0.text })
      packed =
        Array(a[...last]) + extra
        + a.dropFirst(last + 1).filter { !$0.fullConsumption || !added.contains($0.text) }
    }
    return (packed, extra)
  }
  func testMotion() throws {
    let e = engine()
    let model = try JapaneseLanguageModelV6(
      bundle: XCTUnwrap(Bundle(path: XCTUnwrap(env["M4_MODEL_BUNDLE"]))))
    e.converter.wholeSentenceLimit = JapaneseLanguageModelV6.azookeyLimit
    for (i, pair) in pairs.enumerated() {
      e.reset()
      var previous: [List] = [[], [], [], [], []]
      var c = ComposingText()
      for (k, ch) in pair.components(separatedBy: " ")[0].enumerated() {
        c.insertAtCursorPosition(String(ch), inputStyle: .direct)
        let base = e.candidates(for: c, revision: k + 1, includeCorrections: false)
        let more = e.wholeSentences.filter {
          $0.fullConsumption && $0.exactReading
            && !Engine.isMalformedSurface($0.text, reading: $0.queryReading)
        }
        let wide = pack(base, more).0
        for (variant, input) in [
          base, wide, pack(base, more, capped: true).0, base, pack(base, more, compact: true).0,
        ].enumerated() {
          let prior = previous[variant]
          let continuity = prior.first.map {
            CandidateContinuity(
              surface: $0.text, reading: $0.reading, input: String(c.convertTarget.dropLast()))
          }
          let (head, tail) = variant >= 3 ? budget(input) : (input, [])
          let now =
            (JapaneseCandidateWorker.rerankWithV6(
              head, reading: c.convertTarget, context: "", continuity: continuity, model: model,
              cancelled: { false }) ?? head) + tail
          let a = Array(prior.prefix(5).map { $0.text })
          let b = Array(now.prefix(5).map { $0.text })
          var common = 0
          var jumps = 0
          for (slot, text) in a.enumerated() {
            if let index = b.firstIndex(of: text) {
              common += 1
              if abs(index - slot) >= 2 { jumps += 1 }
            }
          }
          record(
            "motion", i, k, variant, common, jumps, base.first?.text == now.first?.text ? 0 : 1,
            prior.isEmpty || now.first?.text.hasPrefix(prior[0].text) == true ? 0 : 1,
            rank(now, pair.components(separatedBy: " ")[1]))
          previous[variant] = now
        }
      }
    }
  }
  func testCost() throws {
    let e = engine()
    let mode = env["STUDY_MODE"] ?? "base"
    e.converter.wholeSentenceLimit = (mode != "base" && mode != "short") ? JapaneseLanguageModelV6.azookeyLimit : 0
    let model = try JapaneseLanguageModelV6(
      bundle: XCTUnwrap(Bundle(path: XCTUnwrap(env["M4_MODEL_BUNDLE"]))))
    for pass in 0...3 {
      for (i, pair) in pairs.enumerated() {
        let key = pair.components(separatedBy: " ")[0]
        let start = ProcessInfo.processInfo.systemUptime
        let a = simple(e, key)
        let b =
          mode != "base" && mode != "short"
          ? pack(
            a,
            e.wholeSentences.filter {
              $0.fullConsumption && $0.exactReading
                && !Engine.isMalformedSurface($0.text, reading: $0.queryReading)
            }, capped: mode == "cap", compact: mode == "compact"
          ).0 : a
        let (head, tail) = (mode == "compact" || mode == "short") ? budget(b) : (b, [])
        let mid = ProcessInfo.processInfo.systemUptime
        let ranked = try XCTUnwrap(
          JapaneseCandidateWorker.rerankWithV6(
            head, reading: key, context: "", continuity: nil, model: model, cancelled: { false }))
        let output = ranked + tail
        let end = ProcessInfo.processInfo.systemUptime
        if pass > 0 {
          record(
            "cost", i, (mid - start) * 1000, (end - mid) * 1000, (end - start) * 1000,
            rank(output, pair.components(separatedBy: " ")[1]))
        }
      }
    }
  }
}
