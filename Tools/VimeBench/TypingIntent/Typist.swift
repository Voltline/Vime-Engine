import CoreGraphics
import Foundation

struct RNG: RandomNumberGenerator {
    var s: UInt64
    init(_ seed: UInt64) { s = seed }
    mutating func next() -> UInt64 {   // splitmix64
        s &+= 0x9E37_79B9_7F4A_7C15
        var z = s
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func u(_ a: Double = 0, _ b: Double = 1) -> Double { a + (b - a) * Double(next() >> 11) / 9007199254740992 }
    mutating func gauss() -> Double { (-2 * log(max(1e-12, u()))).squareRoot() * cos(2 * .pi * u()) }
    mutating func pick<T>(_ a: [T]) -> T { a[Int(next() % UInt64(a.count))] }
}

/// How often a typist sees a wrong key at once and backspaces.
let noticeRate = Double(ProcessInfo.processInfo.environment["NOTICE"] ?? "0.8")!

enum Family: String, CaseIterable { case A, B, C, D, E, F }
enum Grip { case both, right, left }
enum Kind: String, CaseIterable { case full, initials, mixed, misspelt, english, abbreviation }

/// What a typist types: shares of the six kinds.
enum Habit: String, CaseIterable {
    case full, initials, balanced, mixed, latin, switches
    func shares(late: Bool) -> [Double] {
        switch self {
        case .full: [0.85, 0.02, 0.03, 0.06, 0.02, 0.02]
        case .initials: [0.15, 0.70, 0.08, 0.02, 0.02, 0.03]
        case .balanced: [0.45, 0.25, 0.12, 0.08, 0.05, 0.05]
        case .mixed: [0.20, 0.20, 0.50, 0.05, 0.025, 0.025]
        case .latin: [0.40, 0.10, 0.05, 0.05, 0.20, 0.20]
        case .switches: (late ? Habit.initials : Habit.full).shares(late: late)
        }
    }
}

/// A made-up typist. Nothing here was measured on a person.
struct Typist {
    let family: Family, id: Int
    private var base = (0.0, 0.0), amp = 0.0, noise = (0.0, 0.0)
    private var own: [Character: (Double, Double)] = [:], ownGrip: [Character: [(Double, Double)]] = [:]
    let drift: (Double, Double)

    init(family: Family, id: Int, seed: UInt64) {
        self.family = family; self.id = id
        var r = RNG(seed)
        noise = (r.u(0.22, 0.31), r.u(0.18, 0.27))
        amp = r.u(0.10, 0.45)
        var sd = (0.09, 0.08)
        switch family {
        case .A, .D, .E: base = (0.04 * r.gauss(), 0.20 + 0.08 * r.gauss())
        case .B: sd = (0.14, 0.14); amp = 0
        case .C: sd = (0, 0); amp = 0
        case .F: sd = (0, 0); amp = 0; noise = (0.13, 0.12)
        }
        for c in "abcdefghijklmnopqrstuvwxyz" {
            own[c] = (sd.0 * r.gauss(), sd.1 * r.gauss())
            ownGrip[c] = (0..<3).map { _ in family == .B ? (0.10 * r.gauss(), 0.10 * r.gauss()) : (0, 0) }
        }
        let still = family == .C || family == .F
        drift = still ? (0, 0) : (r.u() < 0.5 ? -0.2 : 0.2, 0.15)
    }

    func mean(_ k: Plane.Region, _ grip: Grip, narrow: Bool) -> (Double, Double) {
        let o = own[k.letter]!, g = ownGrip[k.letter]![grip == .both ? 0 : grip == .right ? 1 : 2]
        var dx = base.0 + o.0 + g.0, dy = base.1 + o.1 + g.1
        let a = narrow ? amp * 0.5 : amp          // the squeezed keyboard is easier to reach
        let far = grip == .right ? (1 - k.u) / 2 : (1 + k.u) / 2, side = grip == .right ? 1.0 : -1.0
        switch (family, grip) {
        case (.A, .both), (.D, .both): dx += 0.08 * k.u
        case (.A, _), (.D, _): dx += side * a * far; dy += 0.35 * a * far
        case (.E, .both): dy += 0.12 * cos(.pi * k.u); dx += 0.06 * sin(.pi * k.u)
        case (.E, _): dx += side * a * far * far * (1 - 0.4 * k.v); dy += a * (0.8 * sin(.pi * far) - 0.3)
        default: break
        }
        return (dx, dy)
    }

    func land(_ k: Plane.Region, _ grip: Grip, narrow: Bool, drift t: Double, previous: Plane.Region?, _ r: inout RNG) -> CGPoint {
        var (dx, dy) = mean(k, grip, narrow: narrow)
        dx += t * drift.0; dy += t * drift.1
        var tail = 1.0
        if family == .D {
            let chi = (0..<4).reduce(0.0) { s, _ in let g = r.gauss(); return s + g * g }
            tail = (4 / max(chi, 0.05)).squareRoot() / 2.0.squareRoot()   // Student t, 4 df, unit variance
            if let p = previous, p.letter != k.letter {
                let x = Double(p.body.midX - k.body.midX), y = Double(p.body.midY - k.body.midY), l = (x * x + y * y).squareRoot()
                dx += 0.12 * x / l; dy += 0.12 * y / l
            }
        }
        dx += tail * noise.0 * r.gauss(); dy += tail * noise.1 * r.gauss()
        return CGPoint(x: k.body.midX + dx * k.body.width, y: k.body.midY + dy * k.body.height)
    }
}

struct Tap {
    let letter: Character, point: CGPoint, again: CGPoint
    let iki: Double, notices: Bool, phase: Int, kind: Kind, narrow: Bool, first: Bool, last: Bool
}

struct Corpus {
    var bySplit: [String: [Kind: [String]]] = [:]
    var english: [String] = []

    init(folder: URL) throws {
        for line in try String(contentsOf: folder.appendingPathComponent("spellings.tsv"), encoding: .utf8).split(separator: "\n") {
            let f = line.split(separator: "\t").map(String.init)
            guard let kind = Kind(rawValue: f[2]), f[3].allSatisfy({ ("a"..."z").contains($0) }) else { continue }
            bySplit[f[0], default: [:]][kind, default: []].append(f[3])
        }
        English.words = try String(contentsOf: folder.appendingPathComponent("english.txt"), encoding: .utf8).split(separator: "\n").map(String.init)
        for line in try String(contentsOf: folder.appendingPathComponent("latin_abbreviations.tsv"), encoding: .utf8).split(separator: "\n") {
            let f = line.split(separator: "\t").map(String.init); abbreviations[f[0], default: []].append(f[1])
        }
        english = English.words.filter { (3...8).contains($0.count) }
    }

    var abbreviations: [String: [String]] = [:]

    func word(_ split: String, _ shares: [Double], _ r: inout RNG) -> (String, Kind) {
        var p = r.u(); let sets = bySplit[split]!
        for (kind, share) in zip(Kind.allCases, shares) {
            p -= share
            if p > 0, kind != .abbreviation { continue }
            switch kind {
            case .full, .initials, .mixed: return (r.pick(sets[kind]!), kind)
            case .misspelt: return (Self.misspell(r.pick(sets[.full]!), &r), kind)
            case .english: return (r.pick(english), kind)
            case .abbreviation: return (r.pick(abbreviations[split]!), kind)
            }
        }
        fatalError()
    }

    /// A spelling the typist means to type, though it is wrong.
    static func misspell(_ word: String, _ r: inout RNG) -> String {
        var w = Array(word)
        let i = Int(r.u() * Double(max(1, w.count - 1)))
        switch Int(r.u() * 4) {
        case 0: if let h = w.indices.first(where: { $0 > 0 && w[$0] == "h" && "zcs".contains(w[$0 - 1]) }) { w.remove(at: h) } else { w.swapAt(i, min(i + 1, w.count - 1)) }
        case 1: if let g = w.indices.first(where: { $0 > 0 && w[$0] == "g" && w[$0 - 1] == "n" }) { w.remove(at: g) } else if w.count > 2 { w.remove(at: i) }
        case 2: w.swapAt(i, min(i + 1, w.count - 1))
        default: if w.count > 2 { w.remove(at: i) }
        }
        return String(w)
    }
}

/// The same taps for every condition.
func session(_ who: Typist, _ habit: Habit, corpus: Corpus, split: String, seed: UInt64, plan: [(phase: Int, taps: Int, grip: Grip, narrow: Bool, drift: Bool)]) -> [Tap] {
    var r = RNG(seed), out: [Tap] = []
    for part in plan {
        var done = 0
        let plane = Plane.of(part.narrow)
        while done < part.taps {
            let (word, kind) = corpus.word(split, habit.shares(late: part.phase > 0), &r)
            var previous: Plane.Region?
            for (i, c) in word.enumerated() {
                let k = plane.region(c), t = part.drift ? min(1, Double(done) / Double(part.taps)) : 0
                out.append(Tap(letter: c, point: who.land(k, part.grip, narrow: part.narrow, drift: t, previous: previous, &r),
                               again: who.land(k, part.grip, narrow: part.narrow, drift: t, previous: nil, &r),
                               iki: i == 0 ? 0.35 : r.u(0.12, 0.42), notices: r.u() < noticeRate,
                               phase: part.phase,
                               kind: kind, narrow: part.narrow, first: i == 0, last: i == word.count - 1))
                previous = k; done += 1
            }
        }
    }
    return out
}
