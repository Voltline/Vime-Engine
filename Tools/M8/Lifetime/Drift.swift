import Foundation

@testable import VimeCore

@main struct Drift {
  typealias Cache = ChinesePersonalRankingCache
  typealias Rank = ChineseCandidateRanking

  struct Row {
    let keys, context, target: String
    let menu: [RimeCandidate]
    let slots: Rank.Slots
    let scores: [Double]
    func order(_ cache: Cache?) -> [String] {
      let personal =
        cache.map { Rank.personal(menu, slots: slots, before: context, input: keys, cache: $0) }
        ?? [:]
      return Rank.order(
        count: menu.count, sentences: Rank.sentenceRun(menu), slots: slots,
        scores: scores, personal: personal
      ).map { menu[$0].text }
    }
  }

  static func fill(
    _ cache: Cache, old: [(String, String)], new: [(String, String)], days: Int, seed: UInt64
  ) {
    var state = seed
    func draw(_ limit: Int) -> Int {
      state = state &* 6_364_136_223_846_793_005 &+ 1
      return Int((state >> 32) % UInt64(limit))
    }
    let start = Date().addingTimeInterval(-30 * 86400)
    let digits = Array("零一二三四五六七八九十百千万两亿")
    for i in 0..<32000 {
      let at = start.addingTimeInterval(Double(i) * 81)
      let pair: (String, String)
      let pairs = i < 32000 - 32000 * days / 30 ? old : new
      if !pairs.isEmpty && draw(100) < 4 {
        pair = pairs[draw(pairs.count)]
      } else {
        let n = draw(100) < 70 ? i + 5000 : draw(1500)
        pair = (
          String([digits[n >> 12], digits[(n >> 8) & 15]]),
          String([digits[(n >> 4) & 15], digits[n & 15]])
        )
      }
      cache.record(prevText: pair.0, committed: pair.1, now: at, exclusionsActive: false)
      if (i + 1) % 8000 == 0 { cache.flushSynchronously() }
    }
  }

  static func main() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let resources = URL(fileURLWithPath: CommandLine.arguments[1])
    let engine = RimeEngine(
      data: resources.appendingPathComponent("RimeData.bundle"), userDirectory: root,
      resetRequests: .init(defaults: UserDefaults(suiteName: UUID().uuidString)!),
      permitsLearning: false)
    defer { RimeEngine.closeUserDictionaries() }
    let model = try ChineseLanguageModel(bundle: Bundle(url: resources)!)
    var rows = [Row]()
    let contexts = ["今天", "明天", "刚才", "我想", "记得", "周末"]
    for line in try String(contentsOfFile: "Tools/M8/holdout.tsv", encoding: .utf8).split(
      separator: "\n")
    {
      let parts = line.split(separator: " ").map(String.init)
      let units = parts.dropFirst()
      let full = units.joined()
      var swap = Array(full)
      var j = swap.count / 2
      while swap[j] == swap[j + 1] { j += 1 }
      swap.swapAt(j, j + 1)
      let mixed = units.enumerated().map {
        $0.offset.isMultiple(of: 2) ? $0.element : String($0.element.prefix(1))
      }.joined()
      for keys in [
        full, mixed, String(units.compactMap(\.first)),
        String(full.prefix(j) + full.dropFirst(j + 1)), String(swap),
      ] {
        let menu = engine.sendAndWait(.setInput(keys)).candidates
        _ = engine.sendAndWait(.clear)
        let slots = Rank.slots(menu, allows: { _ in true })
        for ctx in contexts {
          let scores =
            slots.canReorder
            ? try model.scores(context: ctx, candidates: slots.all.map { menu[$0].genuine }) : []
          rows.append(
            Row(
              keys: keys, context: ctx, target: parts[0], menu: menu, slots: slots, scores: scores))
        }
      }
    }
    let base = rows.map { $0.order(nil) }
    let ids = rows.indices.filter { $0 % (contexts.count * 5) < contexts.count }
    print(
      "rows", rows.count, "eligible", rows.filter { $0.slots.canReorder }.count,
      "top1", rows.indices.filter { base[$0].first == rows[$0].target }.count,
      "top5", rows.indices.filter { base[$0].prefix(5).contains(rows[$0].target) }.count)

    let pairs = ids.compactMap { i -> (String, String, String)? in
      let r = rows[i]
      guard
        let alt = base[i].first(where: { text in
          text != r.target && r.slots.all.contains { r.menu[$0].text == text }
        })
      else { return nil }
      return (r.context, alt, r.target)
    }
    print("paired", pairs.count)
    for days in [0, 1, 3, 7, 14, 30] {
      for seed: UInt64 in [17, 59, 113, 227, 509, 859, 1201, 1427, 1609, 1901, 2027, 2221] {
        var out = [[String]]()
        for mode in [Cache.Capacity.standard, .probation] {
          let cache = Cache(directory: nil, parameters: .init(capacity: mode))
          fill(
            cache, old: pairs.map { ($0.0, $0.1) }, new: pairs.map { ($0.0, $0.2) }, days: days,
            seed: seed)
          out.append(rows.map { $0.order(cache).first ?? "" })
        }
        var win = 0
        var loss = 0
        var old = 0
        var a = 0
        var b = 0
        for i in rows.indices {
          let u = out[0][i] == rows[i].target
          let v = out[1][i] == rows[i].target
          if u { old += 1 }
          if u && !v { loss += 1 }
          if !u && v { win += 1 }
          if base[i].first == rows[i].target {
            if !u { a += 1 }
            if !v { b += 1 }
          }
        }
        print("drift", days, seed, old, win, loss, a, b)
        for j in 0..<(rows.count / 30) {
          var net = 0
          for i in (30 * j)..<(30 * j + 30) {
            net += (out[1][i] == rows[i].target ? 1 : 0) - (out[0][i] == rows[i].target ? 1 : 0)
          }
          print("item", days, seed, j, net)
        }
        fflush(stdout)
      }
    }
  }
}
