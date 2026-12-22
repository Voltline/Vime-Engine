import CoreGraphics
import Foundation
@testable import VimeCore

/// What may stop a correction that KeyHitCorrection asked for.
enum Rule {
    case existing, off
    /// One abbreviated initial is never implausible: a global abbreviationWeight above the threshold.
    case weight
    case insideKey, afterInitials
    case joint
}

struct Count: Hashable { let phase: Int, kind: Kind }
/// `fixed`, `broken`: against the painted key. `again`: taps typed anew after a backspace; `againWrong`: wrong once more.
struct Tally { var n = 0, painted = 0, right = 0, fixed = 0, broken = 0, inside = 0, centre = 0, again = 0, againWrong = 0 }

private struct Pending { let letter: Character, point: CGPoint, body: CGRect, narrow: Bool, reassigned: Bool }

/// Replays taps through iOS's resolver and learning rules with the engine's
/// own per-key calibration (see M9.3); only `rule` differs between conditions.
func replay(_ taps: [Tap], _ rule: Rule, english: Bool = true) -> [Count: Tally] {
    let calibration = KeyHitCalibration(directory: nil)
    let intent = PinyinTypingIntent()
    var tally: [Count: Tally] = [:], held = "", pending: [Pending] = []
    func run(_ point: CGPoint, _ iki: Double, _ plane: Plane) -> Resolved? {
        let typed = held, now = intent
        let veto: (KeyHitCorrection.Key, KeyHitCorrection.Key, CGPoint, String) -> Bool = { touched, neighbour, p, _ in
            switch rule {
            case .existing: false
            case .off: true
            case .weight: (KeyHitCorrection.pinyinPrior(after: typed)?(touched.letter) ?? 0) >= KeyHitCorrection.abbreviationWeight * 0.999
            case .insideKey: plane.region(touched.letter).body.contains(p)
            case .afterInitials: PinyinSpellingCorrection.abbreviated(typed)
            case .joint: now.keeps(touched, over: neighbour, at: p, after: typed, english: english ? English.begins : { _ in false })
            }
        }
        return resolve(point, on: plane, iki: iki, held: typed, veto: veto, english: english) { calibration.effectiveModel(for: $0.letter, in: plane.bucket) }
    }
    for tap in taps {
        if tap.first { held = ""; pending = [] }
        let plane = Plane.of(tap.narrow), result = run(tap.point, tap.iki, plane), at = Count(phase: tap.phase, kind: tap.kind)
        let right = result?.letter == tap.letter, painted = result?.raw == tap.letter
        var t = tally[at] ?? Tally()
        t.n += 1; t.painted += painted ? 1 : 0; t.right += right ? 1 : 0; t.fixed += right && !painted ? 1 : 0
        if painted, !right {
            t.broken += 1
            if plane.region(tap.letter).body.contains(tap.point) { t.inside += 1 }
            if KeyHitCalibration.isInRawKeyAnchorZone(point: tap.point, body: plane.region(tap.letter).body) { t.centre += 1 }
        }
        func keep(_ r: Resolved, _ p: CGPoint) {
            held.append(r.letter)
            pending.append(.init(letter: r.letter, point: p, body: r.body, narrow: tap.narrow, reassigned: r.reassigned))
        }
        if let result, right || !tap.notices { keep(result, tap.point) }
        else if tap.notices {   // backspace, then once more
            let second = run(tap.again, 0.5, plane)
            t.again += 1; t.againWrong += second?.letter == tap.letter ? 0 : 1
            if let second {
                if let result, second.letter != result.letter,
                   abs(result.body.midX - second.body.midX) <= second.body.width * 1.6, abs(result.body.midY - second.body.midY) <= second.body.height * 1.4 {
                    calibration.learnNeighborCorrection(intendedLetter: second.letter, mistypedLetter: result.letter, mistypedPoint: tap.point, intendedBody: second.body, bucket: plane.bucket)
                }
                keep(second, tap.again)
            }
        }
        tally[at] = t
        if tap.last {
            for p in pending where !p.reassigned { calibration.learnCommittedTap(letter: p.letter, point: p.point, body: p.body, bucket: Plane.of(p.narrow).bucket) }
            pending = []
        }
    }
    return tally
}

extension PinyinSpellingCorrection {
    /// Whether the letters read only with an initial before the last unit.
    static func abbreviated(_ typed: String) -> Bool {
        let s = Array(typed)
        var full = [true] + [Bool](repeating: false, count: s.count)
        for e in 1..<(s.count + 1) { full[e] = (max(0, e - 6)..<e).contains { full[$0] && syllables.contains(String(s[$0..<e])) } }
        return !(0...s.count).contains { full[$0] && ($0 == s.count || KeyHitCorrection.pinyinPrefixes.contains(String(s[$0...]))) }
    }
}