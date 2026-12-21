import Foundation

@_spi(M8Survey) @testable import VimeCore

// Eight feature combinations and a duplicate control. No host text or menu is exported.
@main @MainActor struct Matrix {
  static func main() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    let resources = URL(fileURLWithPath: CommandLine.arguments[1])
    let model = try ChineseLanguageModel(bundle: Bundle(url: resources)!)
    let storage = JapaneseCandidateWorker.LanguageModelStorage.shared
    _ = try model.scores(context: "", candidates: ["早餐", "出门"])
    JapaneseCandidateWorker.modelQueue.sync { storage.useChinese(model) }
    let lines = try String(contentsOfFile: "Tools/M8/holdout.tsv", encoding: .utf8).split(
      separator: "\n")
    let words = lines.map { $0.split(separator: " ").map(String.init) }
    let engine = RimeEngine(
      data: resources.appendingPathComponent("RimeData.bundle"), userDirectory: root,
      resetRequests: .init(defaults: UserDefaults(suiteName: UUID().uuidString)!),
      permitsLearning: true)
    let day = Date().timeIntervalSince1970 / 86400
    var inputs = [ChineseInputSession]()
    var trials = [ChineseActiveTrial?]()
    for mask in 0...8 {
      let dir = root.appendingPathComponent(String(mask))
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
      let defaults = UserDefaults(suiteName: UUID().uuidString)!
      let normal = ChinesePersonalRankingCache(directory: nil)
      let input = ChineseInputSession(
        engine: engine, exclusionsApply: { false },
        userDictionary: .init(directory: dir, defaults: defaults), learningCache: normal)
      input.leftContextProvider = { "今天" }
      input.sentMessageProvider = { nil }
      input.setChineseLanguageModel(true)
      input.configureTrial(
        cache: mask & 1 != 0, spelling: mask & 2 != 0, corrections: mask & 4 != 0,
        resetID: nil, defaults: defaults, directory: dir, field: { "fixture" })
      // Test-only access to the instance actually used in the session; no production hook.
      let t = Mirror(reflecting: input).descendant("trial") as? ChineseActiveTrial
      precondition((t != nil) == (mask > 0 && mask < 8))
      let cache = t?.cache ?? normal
      for k in 0..<4 {
        for w in words {
          cache.record(
            prevText: "今天", committed: w[0],
            now: Date(timeIntervalSince1970: (day - 10 + Double(k)) * 86400),
            exclusionsActive: false)
        }
      }
      for i in 0..<2000 {
        cache.record(prevText: "餐点", committed: "饮品" + String(i), exclusionsActive: false)
      }
      for i in 0..<60 {
        let f =
          i % 2 == 0
          ? ChineseBehaviorFeatures(letters: "wxykl", preedit: "w x y k l")!
          : ChineseBehaviorFeatures(letters: "woxykle", preedit: "wo x y k le")!
        t?.kept(f, day: day - 1)
        if i < 6 {
          for kind in [ChineseCorrectionKind.spelling, .sentence] {
            t?.keptSkip(
              .init(kind: kind, fingerprint: i, document: "fixture", expected: "早餐"), text: "早餐")
          }
        }
      }
      trials.append(t)
      inputs.append(input)
    }
    let warm = inputs[0]
    _ = warm.type("zaocan")
    try await Task.sleep(for: .seconds(2))
    warm.reset(preservingContext: false)
    try await Task.sleep(for: .milliseconds(100))
    print("id form mask rank leadDiff top5Diff budget extra deferred cacheHit timeout")
    var sample = 0
    for (id, w) in words.enumerated() {
      let units = w.dropFirst()
      let full = units.joined()
      let mixed = units.enumerated().map {
        $0.offset.isMultiple(of: 2) ? $0.element : String($0.element.prefix(1))
      }.joined()
      var swap = Array(full)
      var j = swap.count / 2
      while swap[j] == swap[j + 1] { j += 1 }
      swap.swapAt(j, j + 1)
      for (form, keys) in [
        full, mixed, String(units.compactMap(\.first)),
        String(full.prefix(j) + full.dropFirst(j + 1)), String(swap),
      ].enumerated() {
        var menus = Array(repeating: [String](), count: 9)
        var flags = Array(repeating: [Int](), count: 9)
        for offset in 0...8 {
          let m = (sample * 5 + offset) % 9
          let input = inputs[m]
          let trial = trials[m]
          func settle() async throws {
            for _ in 0..<1000 {
              if input.candidatesAreCurrent { return }
              try await Task.sleep(for: .milliseconds(2))
            }
            throw NSError(domain: "Timeout", code: 1)
          }
          input.reset(preservingContext: false)
          try await settle()
          _ = input.type(keys)
          try await settle()
          try await Task.sleep(for: .milliseconds(135))
          for _ in 0..<150 where input.hasPendingGeneration {
            try await Task.sleep(for: .milliseconds(3))
          }
          precondition(input.raw == keys)
          menus[m] = input.stripPresentations.map(\.text)
          flags[m] = [
            input.scheduledSearchBudget == .reusePool, trial?.extraIndex != nil,
            trial?.deferred == true, trial?.ranking?.baseline != nil, input.hasPendingGeneration,
          ].map { $0 ? 1 : 0 }
          input.reset(preservingContext: false)
          try await settle()
        }
        for m in 0...8 {
          print(
            id, form, m, (menus[m].firstIndex(of: w[0]) ?? -1) + 1,
            menus[0].first == menus[m].first ? 0 : 1,
            menus[0].prefix(5) == menus[m].prefix(5) ? 0 : 1,
            flags[m].map(String.init).joined(separator: " "))
        }
        fflush(stdout)
        sample += 1
      }
    }
    JapaneseCandidateWorker.modelQueue.sync { storage.release() }
  }
}
