import Foundation

@_spi(M8Survey) @testable import VimeCore

typealias Cache = ChinesePersonalRankingCache
typealias Form = BehaviorSpellingForm
typealias Model = PersonalBehaviorModel
struct RandomStream {
  var seed: UInt64
  mutating func draw(_ bound: Int) -> Int {
    seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
    return Int((seed >> 32) % UInt64(bound))
  }
}
func time(_ day: Double) -> Date { Date(timeIntervalSince1970: 1_700_000_040 + day * 86400) }
let digits = Array("零一二三四五六七八九十百千万两亿")
func pair(_ n: Int) -> (String, String) {
  (
    String([digits[(n >> 12) & 15], digits[(n >> 8) & 15]]),
    String([digits[(n >> 4) & 15], digits[n & 15]])
  )
}
func weight(_ model: Model, _ form: Form, _ day: Int) -> Double {
  model.predict(
    for: .init(
      correctionKind: .abbreviationExpansion, lengthBucket: .medium, spellingForm: form,
      slot: .third, publicCorrectProb: 0, displacedStandardMass: 0, publicWouldShow: false,
      timestampDays: Double(day))
  ).searchBudgetPreference.multiplier
}
func ms(_ x: Double) -> Int { Int((x * 1000).rounded()) }
let points = [1, 7, 30, 90, 180, 365]
@main @MainActor struct Life {
  static func main() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    if CommandLine.arguments.count > 1 {
      try resources(Int(CommandLine.arguments[1])!, dir)
      return
    }
    try transient(dir)
    try channels(dir)
    try capacity(dir)
  }

  static func transient(_ dir: URL) throws {
    for mode in [Cache.Capacity.standard, .probation] {
      let c = Cache(directory: nil, parameters: .init(capacity: mode))
      for i in 1...6 {
        c.record(prevText: "今天", committed: "吃面", now: time(0), exclusionsActive: false)
        if i <= 2 {
          c.recordNegative(
            prevText: "今天", input: "cm", rejected: "出门", weight: Cache.Policy.undoWeight,
            now: time(0), exclusionsActive: false)
        }
        print(
          "coldCache", mode.rawValue, i, ms(c.bonus(prevText: "今天", candidate: "吃面", now: time(0))),
          ms(c.penalty(prevText: "今天", input: "cm", candidate: "出门", now: time(0))))
      }
      for n in [1, 2, 6] {
        let cache = Cache(directory: nil, parameters: .init(capacity: mode))
        for _ in 0..<n {
          cache.record(prevText: "明天", committed: "吃面", now: time(0), exclusionsActive: false)
          cache.recordNegative(
            prevText: "明天", input: "cm", rejected: "出门", weight: Cache.Policy.undoWeight,
            now: time(0), exclusionsActive: false)
        }
        for d in [0, 7, 14, 30, 60, 90, 180, 365] {
          print(
            "forgetCache", mode.rawValue, n, d,
            ms(cache.bonus(prevText: "明天", candidate: "吃面", now: time(Double(d)))),
            ms(cache.penalty(prevText: "明天", input: "cm", candidate: "出门", now: time(Double(d)))))
        }
      }
    }
    for n in [1, 4, 6, 30, 120] {
      var m = Model()
      for i in 1...n {
        m.recordSpellingCommit(eventID: UInt64(i), length: .medium, form: .abbreviated, day: 0)
        if n == 120 && i <= 10 { print("coldSpell", i, ms(weight(m, .abbreviated, 0))) }
      }
      let last = (0...365).last { weight(m, .abbreviated, $0) > 1 } ?? -1
      var changed = 0
      while weight(m, .abbreviated, 0) > 1 && changed < 500 {
        changed += 1
        m.recordSpellingCommit(
          eventID: UInt64(n + changed), length: .medium, form: .fullPinyin, day: 0)
      }
      print("forgetSpell", n, last, changed)
    }
    let suite = UserDefaults(suiteName: UUID().uuidString)!
    func open() -> ChineseActiveTrial {
      .init(
        options: .init(cache: false, spelling: false, corrections: true, resetID: nil),
        defaults: suite, directory: dir, field: { "test" })
    }
    let t = open()
    for i in 1...8 {
      let skip = ChineseActiveTrial.Skip(
        kind: .spelling, fingerprint: i, document: "test", expected: "早点")
      let ok = t.keptSkip(skip, text: "早点")
      precondition(!t.keptSkip(skip, text: "早点"))
      print("coldCorrect", i, ok ? 1 : 0, swap(t) ? 1 : 0)
    }
    precondition(!swap(open()))
    for _ in 0..<10000 { precondition(swap(t)) }
    t.accepted(.sentence)
    precondition(swap(t))
    t.accepted(.spelling)
    precondition(!swap(t))
    print("forgetCorrect", 10000, 1, 0, 0)
  }

  static func swap(_ t: ChineseActiveTrial) -> Bool {
    var slots: [ChineseCandidateList.Slot] = [.rime(0), .correction(0), .rime(1)]
    t.placeCorrection(
      &slots,
      candidates: [
        RimeCandidate(text: "早餐", comment: nil), RimeCandidate(text: "早点", comment: nil),
      ]
    ) { _ in .spelling }
    precondition(slots.first == .rime(0))
    return slots[2] == .correction(0)
  }

  static func channels(_ dir: URL) throws {
    // Probabilities are stress settings. Events are explicit and exogenous.
    for seed in 1...36 {
      var rng = RandomStream(seed: UInt64(seed))
      for profile in 0...2 {
        var m = Model()
        var event: UInt64 = 0
        var useA = 0
        var useM = 0
        var seenA = 0
        var seenM = 0
        for day in 1...365 {
          let p = profile == 0 ? (3, 8) : (profile == 1 || day <= 180 ? (65, 20) : (5, 75))
          for _ in 0..<12 {
            let x = rng.draw(100)
            let f: Form = x < p.0 ? .abbreviated : (x < p.0 + p.1 ? .mixedPinyin : .fullPinyin)
            if f == .abbreviated {
              seenA += 1
              if weight(m, f, day) > 1 { useA += 1 }
            }
            if f == .mixedPinyin {
              seenM += 1
              if weight(m, f, day) > 1 { useM += 1 }
            }
            event += 1
            m.recordSpellingCommit(eventID: event, length: .medium, form: f, day: Double(day))
          }
          if points.contains(day) || [181, 183, 187, 194, 210, 240, 270].contains(day) {
            let data = try m.encodeSnapshot()
            let old = weight(m, .abbreviated, day)
            m = try Model.decodeSnapshot(data)
            precondition(abs(old - weight(m, .abbreviated, day)) < 1e-8)
            print(
              "spell", profile, seed, day, ms(old), ms(weight(m, .mixedPinyin, day)),
              old > 1 ? 1 : 0, weight(m, .mixedPinyin, day) > 1 ? 1 : 0,
              seenA, useA, seenM, useM, data.count)
            useA = 0
            useM = 0
            seenA = 0
            seenM = 0
          }
        }
      }
    }
    let suite = UserDefaults(suiteName: UUID().uuidString)!
    for size in [2, 8, 24] {
      for seed in 1...36 {
        var rng = RandomStream(seed: UInt64(seed))
        var good = 0
        var bad = 0
        var want = 0
        var other = 0
        var armed = 0
        var reset = 0
        for day in 1...365 {
          let t = ChineseActiveTrial(
            options: .init(cache: false, spelling: false, corrections: true, resetID: nil),
            defaults: suite, directory: dir, field: { "test" })
          for k in 0..<size {
            let preferred = rng.draw(100) < (day <= 180 ? 10 : 80)
            let moved = swap(t)
            if preferred {
              want += 1
              if moved {
                bad += 1
                reset += 1
              }
              t.accepted(.spelling)
            } else {
              other += 1
              if moved { good += 1 }
              // After the swap a literal tap no longer skips a preceding correction.
              if !moved && rng.draw(100) < 70 {
                t.keptSkip(
                  .init(kind: .spelling, fingerprint: k, document: "test", expected: "早点"),
                  text: "早点")
                if swap(t) { armed += 1 }
              }
            }
          }
          if points.contains(day) || day == 181 {
            print("correct", size, seed, day, good, bad, other, want, armed, reset)
            good = 0
            bad = 0
            want = 0
            other = 0
            armed = 0
            reset = 0
          }
        }
      }
    }
  }

  static func capacity(_ dir: URL) throws {
    for seed in [17, 59, 113, 227, 509] {
      for mode in [Cache.Capacity.standard, .probation] {
        let root = dir.appendingPathComponent(UUID().uuidString)
        func open() -> Cache { Cache(directory: root, parameters: .init(capacity: mode)) }
        var c = open()
        var rng = RandomStream(seed: UInt64(seed))
        var seen = [Int: Int]()
        var hits = 0
        var eligible = 0
        var hot = 0
        var hotN = 0
        for day in 1...365 {
          for k in 0..<120 {
            let n = rng.draw(100)
            let id =
              n < 65
              ? 8000 + (day - 1) * 120 + k
              : (n < 75 ? rng.draw(64) : 64 + rng.draw(1800) + (day > 180 ? 900 : 0))
            let (ctx, text) = pair(id)
            let now = time(Double(day) + Double(k) / 120)
            if seen[id, default: 0] >= 2 {
              let hit = c.bonus(prevText: ctx, candidate: text, now: now) > 0
              eligible += 1
              if hit { hits += 1 }
              if id < 64 {
                hotN += 1
                if hit { hot += 1 }
              }
            }
            seen[id, default: 0] += 1
            c.record(prevText: ctx, committed: text, now: now, exclusionsActive: false)
          }
          if points.contains(day) || [181, 187, 210].contains(day) {
            c.flushSynchronously()
            let count = c.entryCount
            let trials = c.trialCount
            c = open()
            precondition(c.entryCount == count)
            print(
              "capacity", mode.rawValue, seed, day, hits, eligible, hot, hotN, count, c.trialCount,
              trials - c.trialCount)
            hits = 0
            eligible = 0
            hot = 0
            hotN = 0
          }
        }
      }
    }
  }
  static func resources(_ mask: Int, _ dir: URL) throws {
    let suite = UserDefaults(suiteName: UUID().uuidString)!
    let t = ChineseActiveTrial(
      options: .init(
        cache: mask & 1 != 0, spelling: mask & 2 != 0, corrections: mask & 4 != 0, resetID: nil),
      defaults: suite, directory: dir, field: { "test" })
    let cache = t.cache ?? Cache(directory: dir)
    let inputs = [("nihao", "ni hao"), ("wxykl", "w x y k l"), ("woxykle", "wo x y k le")].map {
      ChineseBehaviorFeatures(letters: $0.0, preedit: $0.1)!
    }
    var rng = RandomStream(seed: 17)
    var check = 0
    func tick() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
    func pct(_ a: [UInt64], _ p: Int) -> Int { Int(a.sorted()[(a.count - 1) * p / 100]) }
    for day in 1...365 {
      var learn = [UInt64]()
      var read = [UInt64]()
      for k in 0..<120 {
        autoreleasepool {
          let n = rng.draw(100)
          let id =
            n < 65
            ? 8000 + (day - 1) * 120 + k
            : (n < 75 ? rng.draw(64) : 64 + rng.draw(1800) + (day > 180 ? 900 : 0))
          let (ctx, text) = pair(id)
          let now = time(Double(day) + Double(k) / 120)
          let f = inputs[k % 3]
          let start = tick()
          cache.record(prevText: ctx, committed: text, now: now, exclusionsActive: false)
          if t.options.spelling { t.kept(f, day: Double(day)) }
          if t.options.corrections {
            if k % 12 == 0 {
              t.accepted(.spelling)
            } else {
              t.keptSkip(
                .init(kind: .spelling, fingerprint: k, document: "test", expected: "早点"), text: "早点"
              )
            }
          }
          learn.append(tick() - start)
          let a = tick()
          if cache.bonus(prevText: ctx, candidate: text, now: now) > 0 { check += 1 }
          if t.options.spelling && t.budget(f, day: Double(day)) == .reusePool { check += 1 }
          if t.options.corrections && swap(t) { check += 1 }
          read.append(tick() - a)
        }
      }
      if CommandLine.arguments.contains("--paced") && (day % 25 == 0 || points.contains(day)) {
        Thread.sleep(forTimeInterval: 1.7)
      }
      if points.contains(day) {
        let a = tick()
        cache.flushSynchronously()
        let write = tick() - a
        let bytes = try FileManager.default.contentsOfDirectory(
          at: dir, includingPropertiesForKeys: nil
        ).reduce(0) { try $0 + Data(contentsOf: $1).count }
        let b = tick()
        let reload = Cache(
          directory: dir, parameters: .init(capacity: t.cache == nil ? .standard : .probation))
        precondition(reload.entryCount == cache.entryCount)
        let data = suite.data(forKey: "m8.active.forms.v1")
        if let data { _ = try Model.decodeSnapshot(data) }
        let delay = tick() - b
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        print(
          "resources", mask, day, bytes, data?.count ?? 0, cache.entryCount, cache.trialCount,
          pct(read, 50), pct(read, 99),
          pct(learn, 50), pct(learn, 99), write, delay, usage.ru_maxrss, check)
      }
    }
  }
}
