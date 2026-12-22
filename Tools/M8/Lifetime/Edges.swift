import Foundation

@_spi(M8Survey) @testable import VimeCore

@main @MainActor struct Edges {
  typealias Cache = ChinesePersonalRankingCache
  typealias G = ChineseSentenceGeneration
  static func main() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    let suite = UserDefaults(suiteName: UUID().uuidString)!
    func make() -> ChineseActiveTrial {
      .init(
        options: .init(cache: false, spelling: false, corrections: true, resetID: nil),
        defaults: suite, directory: root, field: { "fixture" })
    }
    let t = make()
    for k in 0..<6 {
      t.keptSkip(
        .init(kind: .spelling, fingerprint: k, document: "fixture", expected: "早点"), text: "早点")
    }
    let rime = ["早餐", "早点", "早茶", "早饭"]
    let cs = rime.map { RimeCandidate(text: $0, comment: nil) }
    for reverse in [false, true] {
      for extra in [false, true] {
        for n in 1...2 {
          let order = reverse ? [1, 0, 2, 3] : [0, 1, 2, 3]
          let pool = [
            G.Pooled(
              text: rime[order[0]], task: 2, model: 1, tokens: 2, rimeRank: 0, generated: false),
            G.Pooled(text: "早上好", task: 1.9, model: 1, tokens: 2),
          ]
          let generated =
            extra
            ? G.supplement(nil, pool: pool, reserve: [], lead: rime[order[0]])!.candidates.map(
              \.text) : []
          var slots = ChineseCandidateList.slots(
            rime: rime, order: order, corrections: Array(["粥", "面包"].prefix(n)),
            correctionLeads: false,
            mixed: 0, placement: .none, phrases: [], generated: generated)
          let first = slots.first
          let prior = slots
          t.placeCorrection(&slots, candidates: cs) { _ in .spelling }
          precondition(slots.first == first)
          print(
            "coexist", reverse ? 1 : 0, extra ? 1 : 0, n, slots != prior ? 1 : 0,
            slots.firstIndex(of: .correction(0))! + 1)
        }
      }
    }
    for n in [0, 1, 2, 3, 4, 5, 6] {
      let c = make()
      for k in 0..<n {
        c.keptSkip(
          .init(kind: .spelling, fingerprint: k, document: "fixture", expected: "早点"), text: "早点")
      }
      let before = c.shouldSwap(.spelling)
      c.keptSkip(
        .init(kind: .spelling, fingerprint: 20, document: "fixture", expected: "早点"), text: "早点")
      print("mistakeCorrect", n, before ? 1 : 0, c.shouldSwap(.spelling) ? 1 : 0)
    }
    for n in [3, 4, 5, 6, 12, 30, 90] {
      var toggled = 0
      var tested = 0
      for a in 0...n {
        var m = PersonalBehaviorModel()
        for i in 0..<n {
          m.recordSpellingCommit(
            eventID: UInt64(i + 1), length: .medium, form: i < a ? .abbreviated : .fullPinyin,
            day: 1)
        }
        func check(_ model: PersonalBehaviorModel) -> Bool {
          model.predict(
            for: .init(
              correctionKind: .abbreviationExpansion, lengthBucket: .medium,
              spellingForm: .abbreviated, slot: .third, publicCorrectProb: 0,
              displacedStandardMass: 0, publicWouldShow: false,
              timestampDays: 1)
          ).searchBudgetPreference.multiplier > 1
        }
        var control = m
        m.recordSpellingCommit(eventID: UInt64(n + 1), length: .medium, form: .abbreviated, day: 1)
        control.recordSpellingCommit(
          eventID: UInt64(n + 1), length: .medium, form: .fullPinyin, day: 1)
        if check(m) != check(control) {
          toggled += 1
          var waited = 0
          while check(m) != check(control) && waited < 500 {
            waited += 1
            for key in [0, 1] {
              let id = UInt64(n + 1 + waited)
              if key == 0 {
                m.recordSpellingCommit(eventID: id, length: .medium, form: .fullPinyin, day: 1)
              } else {
                control.recordSpellingCommit(
                  eventID: id, length: .medium, form: .fullPinyin, day: 1)
              }
            }
          }
          print("unstable", n, a, waited)
        }
        tested += 1
      }
      print("mistakeSpell", n, toggled, tested)
    }
    // Positive and negative evidence with mixed lengths, long enough to hit both storage bounds.
    for cap in [Cache.Capacity.standard, .probation] {
      let dir = root.appendingPathComponent(cap.rawValue)
      func open() -> Cache { Cache(directory: dir, parameters: .init(capacity: cap)) }
      let c = open()
      let base = Date(timeIntervalSince1970: 1_700_000_040)
      for i in 0..<42000 {
        let n = i < 12000 ? i % 3000 : i
        let d = base.addingTimeInterval(Double(i) * 600)
        let ctx = "点心"
        let text = "今天下午想去买一份巧克力蛋糕" + String(n)
        c.record(prevText: ctx, committed: text, now: d, exclusionsActive: false)
        if i % 4 == 0 {
          c.recordNegative(
            prevText: ctx, input: "dianxin", rejected: "蛋挞" + String(n), now: d,
            exclusionsActive: false)
        }
        if [6000, 12000, 24000, 42000].contains(i + 1) {
          c.flushSynchronously()
          let files =
            (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil))
            ?? []
          let bytes = try files.reduce(0) { try $0 + Data(contentsOf: $1).count }
          let r = open()
          precondition(bytes > 0 && c.entryCount > 0 && r.entryCount > 0)
          print(
            "pressure", cap.rawValue, i + 1, bytes, c.entryCount, r.entryCount, c.trialCount,
            r.trialCount, c.penaltyEntryCount, r.penaltyEntryCount)
        }
      }
    }
  }
}
