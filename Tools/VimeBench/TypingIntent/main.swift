import CoreGraphics
import Foundation
@testable import VimeCore

// Driver arguments are supplied by run.sh.
let data = URL(fileURLWithPath: CommandLine.arguments[1]), out = URL(fileURLWithPath: CommandLine.arguments[2])
let steps = Set(CommandLine.arguments.dropFirst(3))
let corpus = try Corpus(folder: data)
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

/// Two passes of at least 3,000 taps. Switch once after the first 1,500.
let journey: [(phase: Int, taps: Int, grip: Grip, narrow: Bool, drift: Bool)] = [
    (0, 1000, .both, false, false), (0, 500, .right, false, false), (1, 500, .right, true, false), (1, 1000, .both, false, true),
]
struct Person { let typist: Typist, habit: Habit, id: Int }
func people(_ families: [Family], _ habits: [Habit], _ each: Int, _ group: UInt64) -> [Person] {
    var all: [Person] = []
    for f in families { for h in habits { for _ in 0..<each {
        all.append(Person(typist: Typist(family: f, id: all.count, seed: group &* 1_000_003 &+ UInt64(all.count) &* 7919), habit: h, id: all.count))
    } } }
    return all
}
func taps(_ p: Person, _ split: String, _ group: UInt64) -> [Tap] {
    session(p.typist, p.habit, corpus: corpus, split: split, seed: group &* 15_485_863 &+ UInt64(p.id) &* 104_729, plan: journey + journey.map { ($0.phase+2,$0.taps,$0.grip,$0.narrow,$0.drift) })
}
func parallel<T>(_ n: Int, _ f: @escaping (Int) -> T) -> [T] {
    var r = [T?](repeating: nil, count: n); let lock = NSLock()
    DispatchQueue.concurrentPerform(iterations: n) { i in let v = f(i); lock.lock(); r[i] = v; lock.unlock() }
    return r.map { $0! }
}
let group: UInt64 = 9131
let english = !steps.contains("noenglish")
let who = people(Family.allCases, Habit.allCases, 8, group)
let rules: [(String, Rule)] = [("existing", .existing), ("fixed", .joint), ("off", .off), ("weight", .weight), ("inside", .insideKey), ("after", .afterInitials)]
let lines = parallel(who.count) { i -> [String] in
    let p = who[i], stream = taps(p, "test", group)
    return rules.flatMap { name, rule in
        replay(stream, rule, english: english).map { c, t in
            "\(name),\(p.typist.family.rawValue),\(p.habit.rawValue),\(p.id),\(c.phase),\(c.kind.rawValue),\(t.n),\(t.painted),\(t.right),\(t.fixed),\(t.broken),\(t.inside),\(t.centre),\(t.again),\(t.againWrong)"
        }.sorted()
    }
}.flatMap { $0 }
try (["rule,family,habit,user,phase,kind,n,painted,right,fixed,broken,inside,centre,again,again_wrong"] + lines).joined(separator: "\n")
    .write(to: out.appendingPathComponent("taps.csv"), atomically: true, encoding: .utf8)
