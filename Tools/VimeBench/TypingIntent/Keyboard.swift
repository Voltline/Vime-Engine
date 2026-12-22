import CoreGraphics
import Foundation
@testable import VimeCore

/// Vime's phone letter plane (KeyboardMetrics.frame at 440 pt), and the
/// one-handed one: the same keys squeezed beside a 72 pt strip.
struct Plane {
    struct Region { let letter: Character; let body: CGRect; let cell: CGRect; let u: Double; let v: Double }
    let regions: [Region]
    let index: [Character: Int]
    let bounds: CGRect
    let bucket: KeyHitCalibration.LayoutBucket

    init(oneHandedRight: Bool) {
        bucket = oneHandedRight ? .oneHandedRight : .portrait
        let left: CGFloat = oneHandedRight ? 72 : 0, factor: CGFloat = oneHandedRight ? 368.0 / 440 : 1
        func frame(_ x: CGFloat, _ row: Int, _ w: CGFloat = 36.8) -> CGRect {
            CGRect(x: left + x * factor, y: CGFloat(row) * 56, width: w * factor, height: 46.5)
        }
        let rows: [[(Character?, CGRect)]] = [
            "qwertyuiop".enumerated().map { ($1, frame(5 + CGFloat($0) * 43.8, 0)) },
            "asdfghjkl".enumerated().map { ($1, frame(27.5 + CGFloat($0) * 43.75, 1)) },
            [(nil, frame(5, 2, 49.6))] + "zxcvbnm".enumerated().map { ($1, frame(70.7 + CGFloat($0) * 43.8, 2)) } + [(nil, frame(385.4, 2, 49.6))],
        ]
        var bounds = CGRect.null
        for row in rows { for case (.some, let f) in row { bounds = bounds.union(f) } }
        var regions: [Region] = []
        for (r, row) in rows.enumerated() {
            for (c, key) in row.enumerated() {
                guard let letter = key.0 else { continue }
                let lo = c == 0 ? left : (row[c - 1].1.maxX + key.1.minX) / 2
                let hi = c == row.count - 1 ? left + 440 * factor : (key.1.maxX + row[c + 1].1.minX) / 2
                regions.append(Region(letter: letter, body: key.1,
                                      cell: CGRect(x: lo, y: CGFloat(r) * 56 - 4.75, width: hi - lo, height: 56),
                                      u: Double((key.1.midX - bounds.midX) / bounds.width * 2), v: Double((key.1.midY - bounds.midY) / bounds.height * 2)))
            }
        }
        self.regions = regions
        self.bounds = bounds
        index = Dictionary(uniqueKeysWithValues: regions.enumerated().map { ($1.letter, $0) })
    }

    static let full = Plane(oneHandedRight: false), narrow = Plane(oneHandedRight: true)
    static func of(_ narrow: Bool) -> Plane { narrow ? Plane.narrow : Plane.full }
    func region(_ letter: Character) -> Region { regions[index[letter]!] }
}

enum English {
    static var words: [String] = []
    static func begins(_ text: String) -> Bool {
        if text.count == 1 { return true }
        var low = 0, high = words.count
        while low < high { let m = (low + high) / 2; if words[m] < text { low = m + 1 } else { high = m } }
        return low < words.count && words[low].hasPrefix(text)
    }
}

/// KeyboardView.chinesePrior for full pinyin.
func chinesePrior(after raw: String) -> KeyHitCorrection.Prior? {
    guard let pinyin = KeyHitCorrection.pinyinPrior(after: raw) else { return nil }
    return { let v = pinyin($0); return v < KeyHitCorrection.implausible && English.begins(raw + String($0)) ? 1 : v }
}

struct Resolved { let letter: Character; let raw: Character; let body: CGRect; let reassigned: Bool; var from: Character? }

/// KeyboardTouchSurface.resolvedRegion then correctedKey; nil on a key that is not a letter.
func resolve(_ point: CGPoint, on plane: Plane, iki: Double?, held: String, veto: ((KeyHitCorrection.Key, KeyHitCorrection.Key, CGPoint, String) -> Bool)? = nil, english: Bool = true, model: (Plane.Region) -> KeyHitCalibration.EffectiveModel) -> Resolved? {
    guard let raw = plane.regions.first(where: { $0.body.contains(point) }) ?? plane.regions.first(where: { $0.cell.contains(point) }) else { return nil }
    var key = raw
    if KeyHitCalibration.isInRawKeyAnchorZone(point: point, body: raw.body) { return .init(letter: raw.letter, raw: raw.letter, body: raw.body, reassigned: false, from: nil) }
    var any = false, best = raw, bestScore = -Double.infinity, rawScore = -Double.infinity
    for c in plane.regions where abs(point.x - c.body.midX) <= c.body.width * 1.15 && abs(point.y - c.body.midY) <= c.body.height * 1.15 {
        let m = model(c)
        if m.weight > 0 { any = true }
        let s = KeyHitCalibration.spatialLogLikelihood(point: point, body: c.body, model: m)
        if c.letter == raw.letter { rawScore = s }
        if s > bestScore { bestScore = s; best = c }
    }
    if any, !(best.letter != raw.letter && raw.body.contains(point) && bestScore < rawScore + KeyHitCalibration.bodySwitchMargin) { key = best }
    var moved = false, touchedLetter = key.letter
    if !KeyHitCalibration.isInRawKeyAnchorZone(point: point, body: key.body) {
        func shifted(_ r: Plane.Region) -> KeyHitCorrection.Key {
            let m = model(r)
            return .init(letter: r.letter, body: m.weight > 0 ? r.body.offsetBy(dx: m.dx * r.body.width, dy: m.dy * r.body.height) : r.body)
        }
        let touched = shifted(key)
        if let choice = KeyHitCorrection.replacement(at: point, touched: touched, neighbours: plane.regions.filter { $0.letter != key.letter }.map(shifted),
                                                     interKeyInterval: iki, prior: { english ? chinesePrior(after: held) : KeyHitCorrection.pinyinPrior(after: held) }) {
            let to = plane.region(choice)
            if !(veto?(touched, shifted(to), point, held) ?? false) { touchedLetter = key.letter; key = to; moved = true }
        }
    }
    return .init(letter: key.letter, raw: raw.letter, body: key.body, reassigned: key.letter != raw.letter, from: moved ? touchedLetter : nil)
}
