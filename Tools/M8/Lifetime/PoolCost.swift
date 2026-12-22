import Foundation

@_spi(M8Survey) @testable import VimeCore

// Time the incremental steps on fixed real pools. Exclude model loading and decoding.
@main @MainActor struct PoolCost {
  typealias G = ChineseSentenceGeneration
  struct Sample: Sendable {
    let pool: [G.Pooled]
    let lead: String
    let baseline: G.Decision?
    let f: ChineseBehaviorFeatures
  }
  nonisolated(unsafe) static var capture: ([G.Pooled], String, Bool)?
  static func main() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    let resources = URL(fileURLWithPath: CommandLine.arguments[1])
    let model = try ChineseLanguageModel(bundle: Bundle(url: resources)!)
    let worker = JapaneseCandidateWorker.LanguageModelStorage.shared
    _ = try model.scores(context: "", candidates: ["出门", "早餐"])
    JapaneseCandidateWorker.modelQueue.sync { worker.useChinese(model) }
    let engine = RimeEngine(
      data: resources.appendingPathComponent("RimeData.bundle"), userDirectory: root,
      resetRequests: .init(defaults: UserDefaults(suiteName: UUID().uuidString)!),
      permitsLearning: false)
    let lines = try String(contentsOfFile: "Tools/M8/Lifetime/fresh.tsv", encoding: .utf8).split(
      separator: "\n")
    var samples = [Sample]()
    let cache = ChinesePersonalRankingCache(directory: nil)
    let t = ChineseActiveTrial(
      options: .init(cache: false, spelling: true, corrections: false, resetID: nil),
      defaults: UserDefaults(suiteName: UUID().uuidString)!, directory: root, field: { "fixture" })
    let day = Date().timeIntervalSince1970 / 86400
    G.poolObserver = { pool, lead, protect in capture = (pool, lead, protect) }
    for line in lines {
      let units = line.split(separator: " ").dropFirst()
      let mixed = units.enumerated().map {
        $0.offset % 2 == 0 ? String($0.element) : String($0.element.prefix(1))
      }.joined()
      for keys in [String(units.compactMap(\.first)), mixed] {
        let state = engine.sendAndWait(.setInput(keys))
        _ = engine.sendAndWait(.clear)
        guard let f = ChineseBehaviorFeatures(letters: keys, preedit: state.preedit),
          !f.fullSyllables,
          let lead = state.candidates.first?.genuine
        else { continue }
        capture = nil
        let actual: G.Decision? = await withCheckedContinuation { cont in
          G.generateAndWeigh(
            budget: .reusePool, keys: keys, leftContext: "", cache: cache, currentLead: lead,
            leadProtected: false,
            rimeCandidates: state.candidates.filter(\.coversInput).map(\.genuine),
            request: .init(deadline: .infinity),
            allows: { _ in true }, completion: { cont.resume(returning: $0) })
        }
        guard let (pool, l, protect) = capture else { continue }
        let baseline = G.decide(pool: pool, currentLead: l, leadProtected: protect)
        let restored = G.supplement(baseline, pool: pool, reserve: [], lead: l)
        precondition(actual?.candidates.map(\.text) == restored?.candidates.map(\.text))
        samples.append(.init(pool: pool, lead: l, baseline: baseline, f: f))
        if samples.count % 3 == 0 { t.kept(f, day: day - 1) }
      }
    }
    G.poolObserver = nil
    JapaneseCandidateWorker.modelQueue.sync { worker.release() }
    precondition(!samples.isEmpty)
    print(
      "pools", samples.count,
      samples.filter { ($0.baseline?.candidates.count ?? 0) < G.maxShown }.count)
    for round in 0..<12 {
      for k in 0..<4 {
        let mode = (k + round) % 4
        var count = 0
        var calls = 0
        var checksum = 0
        let begin = DispatchTime.now().uptimeNanoseconds
        for _ in 0..<200 {
          for s in samples {
            let decision = mode >= 2 ? t.budget(s.f, day: day) == .reusePool : mode == 1
            if decision { count += 1 }
            if decision && mode != 2 && (s.baseline?.candidates.count ?? 0) < G.maxShown {
              calls += 1
              checksum +=
                G.supplement(s.baseline, pool: s.pool, reserve: [], lead: s.lead)?.candidates.count
                ?? 0
            } else {
              checksum += s.baseline?.candidates.count ?? 0
            }
          }
        }
        let ns = (DispatchTime.now().uptimeNanoseconds - begin) / UInt64(200 * samples.count)
        print("cost", round, mode, ns, count / 200, calls / 200, checksum / 200)
      }
    }
  }
}
