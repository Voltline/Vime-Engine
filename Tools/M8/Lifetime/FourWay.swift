import Foundation

@_spi(M8Survey) @testable import VimeCore

// Frozen, synthetic histories. Only numeric outcomes leave the replay.
@main @MainActor struct FourWay {
  static func main() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    let resources = URL(fileURLWithPath: CommandLine.arguments[1])
    let model = try ChineseLanguageModel(bundle: Bundle(url: resources)!)
    let storage = JapaneseCandidateWorker.LanguageModelStorage.shared
    _ = try model.scores(context: "", candidates: ["早餐", "出门"])
    JapaneseCandidateWorker.modelQueue.sync { storage.useChinese(model) }
    let lines = try String(contentsOfFile: "Tools/M8/Lifetime/fresh.tsv", encoding: .utf8).split(
      separator: "\n")
    let words = lines.map { $0.split(separator: " ").map(String.init) }
    let engine = RimeEngine(
      data: resources.appendingPathComponent("RimeData.bundle"), userDirectory: root,
      resetRequests: .init(defaults: UserDefaults(suiteName: UUID().uuidString)!),
      permitsLearning: true)
    let day = Date().timeIntervalSince1970 / 86400
    var rng: UInt64 = 7919
    func draw(_ n: Int) -> Int {
      rng = rng &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return Int((rng >> 32) % UInt64(n))
    }
    func cpu() -> Int {
      var u = rusage()
      getrusage(RUSAGE_SELF, &u)
      return (u.ru_utime.tv_sec + u.ru_stime.tv_sec) * 1_000_000
        + Int(u.ru_utime.tv_usec + u.ru_stime.tv_usec)
    }
    // 12 people, 3 spelling profiles. Two users never share a suite or journal.
    let rates = [[85, 8, 7], [15, 70, 15], [15, 15, 70]]
    var inputs = [ChineseInputSession]()
    var trials = [ChineseActiveTrial?]()
    for i in 0..<14 {
      let dir = root.appendingPathComponent(String(i))
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
      let defaults = UserDefaults(suiteName: UUID().uuidString)!
      let input = ChineseInputSession(
        engine: engine, exclusionsApply: { false },
        userDictionary: .init(directory: dir, defaults: defaults),
        learningCache: .init(directory: nil))
      input.leftContextProvider = { "" }
      input.sentMessageProvider = { nil }
      input.setChineseLanguageModel(true)
      if i == 1 { input.publicSearchBudget = .reusePool }
      if i >= 2 {
        var m = PersonalBehaviorModel()
        let rate = rates[(i - 2) % 3]
        for k in 0..<360 {
          let v = draw(100)
          let form: BehaviorSpellingForm =
            v < rate[0] ? .fullPinyin : (v < rate[0] + rate[1] ? .abbreviated : .mixedPinyin)
          m.recordSpellingCommit(
            eventID: UInt64(k + 1), length: [.short, .medium, .long][k % 3], form: form,
            day: day - 10 + Double(k / 36))
        }
        defaults.set(try m.encodeSnapshot(), forKey: "m8.active.forms.v1")
        input.configureTrial(
          cache: false, spelling: true, corrections: false, resetID: nil, defaults: defaults,
          directory: dir, field: { "fixture" })
      }
      let trial = Mirror(reflecting: input).descendant("trial") as? ChineseActiveTrial
      precondition((trial != nil) == (i >= 2))
      inputs.append(input)
      trials.append(trial)
    }
    let warm = inputs[0]
    _ = warm.type("zaocan")
    try await Task.sleep(for: .seconds(2))
    warm.reset(preservingContext: false)
    try await Task.sleep(for: .milliseconds(100))
    print(
      "id form owner donor arm rank leadDiff fiveDiff budget extra pending cpuUs firstUs settledUs policyMask"
    )
    for (id, w) in words.enumerated() {
      let units = w.dropFirst()
      let full = units.joined()
      var mixed = ""
      let keep = draw(units.count)
      let drop = (keep + 1 + draw(units.count - 1)) % units.count
      for (j, s) in units.enumerated() {
        mixed += (j == keep || (j != drop && draw(2) == 1)) ? s : String(s.prefix(1))
      }
      var swap = Array(full)
      var j = 1 + draw(swap.count - 2)
      while swap[j] == swap[j + 1] { j = (j + 1) % (swap.count - 1) }
      swap.swapAt(j, j + 1)
      let miss = 1 + draw(full.count - 2)
      let keysList = [
        full, String(units.compactMap(\.first)), mixed,
        String(full.prefix(miss) + full.dropFirst(miss + 1)), String(swap),
      ]
      for (form, keys) in keysList.enumerated() {
        let probs = form < 3 ? rates.map { $0[form] } : [1, 1, 1]
        let n = draw(probs.reduce(0, +))
        let group = n < probs[0] ? 0 : (n < probs[0] + probs[1] ? 1 : 2)
        let owner = group + 3 * draw(4)
        let donor = (owner + 1 + draw(11)) % 12
        let ids = [0, 1, owner + 2, donor + 2, 0]
        var menus = Array(repeating: [String](), count: 5)
        var flags = Array(repeating: [Int](), count: 5)
        var mask = 0
        for offset in 0..<5 {
          let arm = (offset + id + form) % 5
          let input = inputs[ids[arm]]
          func settle() async throws {
            for _ in 0..<1000 {
              if input.candidatesAreCurrent { return }
              try await Task.sleep(for: .milliseconds(1))
            }
            throw NSError(domain: "Timeout", code: 1)
          }
          input.reset(preservingContext: false)
          try await settle()
          let before = cpu()
          let start = DispatchTime.now().uptimeNanoseconds
          _ = input.type(keys)
          try await settle()
          let first = Int((DispatchTime.now().uptimeNanoseconds - start) / 1000)
          try await Task.sleep(for: .milliseconds(132))
          for _ in 0..<180 where input.hasPendingGeneration {
            try await Task.sleep(for: .milliseconds(3))
          }
          let duration = Int((DispatchTime.now().uptimeNanoseconds - start) / 1000)
          let used = cpu() - before
          precondition(input.raw == keys)
          menus[arm] = input.stripPresentations.map(\.text)
          let extra = trials[ids[arm]]?.extraIndex != nil
          flags[arm] = [
            input.scheduledSearchBudget == .reusePool ? 1 : 0, extra ? 1 : 0,
            input.hasPendingGeneration ? 1 : 0, used, first, duration,
          ]
          if arm == 1 && input.scheduledSearchBudget == .reusePool {
            let state = Mirror(reflecting: input).descendant("state") as! RimeState
            let f = ChineseBehaviorFeatures(letters: keys, preedit: state.preedit)!
            for k in 0..<12 where trials[k + 2]!.budget(f, day: day) == .reusePool {
              mask |= 1 << k
            }
          }
          input.reset(preservingContext: false)
          try await settle()
        }
        for arm in 0..<5 {
          let menu = menus[arm]
          print(
            id, form, owner, donor, arm, (menu.firstIndex(of: w[0]) ?? -1) + 1,
            menu.first == menus[0].first ? 0 : 1, menu.prefix(5) == menus[0].prefix(5) ? 0 : 1,
            flags[arm].map(String.init).joined(separator: " "), mask)
        }
        fflush(stdout)
      }
    }
    JapaneseCandidateWorker.modelQueue.sync { storage.release() }
  }
}
