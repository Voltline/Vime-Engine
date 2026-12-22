import CoreGraphics
import Foundation

/// A veto for an existing full-pinyin correction. Weigh full, mixed and
/// abbreviated readings, English and unknown strings against the touch.
/// Each decision depends only on this composition. Nothing is persisted.
public nonisolated struct PinyinTypingIntent: Sendable {
    public init() {}

    private static let shares = [0.70, 0.12, 0.12, 0.03, 0.03]
    private static let initialShares = [0.01, 0.5, 0.98]
    private static let englishLetter = 0.05
    private static let englishLater = 0.4
    private static let margin = -3.0

    /// Whether to type `touched` although `KeyHitCorrection.replacement` chose
    /// `neighbour`. Bodies are the ones given to it, moved by the learned offsets;
    /// `english` tells whether letters begin an English word.
    public func keeps(_ touched: KeyHitCorrection.Key, over neighbour: KeyHitCorrection.Key, at point: CGPoint, after typed: String,
                      english: (String) -> Bool = { _ in false }) -> Bool {
        guard touched.body.width > 0, touched.body.height > 0,
              neighbour.body.width > 0, neighbour.body.height > 0,
              point.x.isFinite, point.y.isFinite else { return false }
        guard let ratio = logRatio(neighbour.letter, touched.letter, after: typed, english: english) else { return false }
        return ratio + Self.fit(point, neighbour.body) - Self.fit(point, touched.body) < Self.margin
    }

    private static func fit(_ p: CGPoint, _ b: CGRect) -> Double {
        let x = Double((p.x - b.midX) / b.width), y = Double((p.y - b.midY) / b.height)
        return -0.5 * (x * x / KeyHitCalibration.defaultVarX + y * y / KeyHitCalibration.defaultVarY)
    }

    /// log P(a next) - log P(b next), or nil when `typed` is not plain letters.
    func logRatio(_ a: Character, _ b: Character, after typed: String, english: (String) -> Bool = { _ in false }) -> Double? {
        guard let letters = Self.pack(typed), let x = Self.pack(String(a))?.first, let y = Self.pack(String(b))?.first, x > 0, y > 0 else { return nil }
        let table = Self.counted
        var pa = 0.0, pb = 0.0
        /// One way's say: how it explains the input so far, and each letter after it.
        func add(_ way: Int, now: Double, a: Double, b: Double) {
            guard now > 0 else { return }
            let weight = Self.shares[way] * now
            pa += weight * a; pb += weight * b
        }
        let count = Double(letters.count)
        for way in 0..<3 {
            let q = Self.initialShares[way], ends = table.ends(letters, q)
            let now = letters.isEmpty ? 1 : table.prefix(letters, ends, q, next: nil)
            guard now > 0 else { continue }
            add(way, now: now, a: table.prefix(letters, ends, q, next: x) / now, b: table.prefix(letters, ends, q, next: y) / now)
        }
        let letter = letters.count < 2 ? Self.englishLetter : Self.englishLater
        add(3, now: letters.isEmpty || english(typed) ? englishChance(letters.count) : 0,
            a: english(typed + String(a)) ? letter : 0, b: english(typed + String(b)) ? letter : 0)
        add(4, now: pow(1.0 / 26, count), a: 1.0 / 26, b: 1.0 / 26)
        guard pa > 0, pb > 0 else { return nil }
        return log(pa) - log(pb)
    }

    private func englishChance(_ count: Int) -> Double {
        pow(Self.englishLetter, Double(min(2, count))) * pow(Self.englishLater, Double(max(0, count - 2)))
    }

    // MARK: - Spellings

    /// a–z as 1–26 and ' as 0; nil for anything else.
    private static func pack(_ text: String) -> [UInt32]? {
        var out: [UInt32] = []
        out.reserveCapacity(text.utf8.count)
        for b in text.utf8 {
            if b == 39 { out.append(0) } else if b >= 97, b <= 122 { out.append(UInt32(b) - 96) } else { return nil }
        }
        return out
    }

    /// Chances of syllables and initials, whole and by their first letters.
    private struct Table: Sendable {
        var syllable: [UInt32: Double] = [:], syllablePrefix: [UInt32: Double] = [:]
        var initial: [UInt32: Double] = [:], initialPrefix: [UInt32: Double] = [:]

        init(_ weights: [String: Double]) {
            let total = weights.values.reduce(0, +)
            for (text, weight) in weights {
                let letters = PinyinTypingIntent.pack(text)!, p = weight / total
                var code: UInt32 = 0
                for c in letters { code = code << 5 | c; syllablePrefix[code, default: 0] += p }
                syllable[code, default: 0] += p
                // 中 is typed z far more often than zh.
                let two = letters.count > 1 && letters[1] == 8 && [26, 3, 19].contains(letters[0])
                initial[letters[0], default: 0] += two ? 0.8 * p : p
                initialPrefix[letters[0], default: 0] += p
                if two { let code = letters[0] << 5 | 8; initial[code, default: 0] += 0.2 * p; initialPrefix[code, default: 0] += 0.2 * p }
            }
        }

        /// The chance of each beginning of the input being whole syllables or initials.
        func ends(_ letters: [UInt32], _ q: Double) -> [Double] {
            var out = [Double](repeating: 0, count: letters.count + 1)
            out[0] = 1
            for start in letters.indices where out[start] > 0 {
                if letters[start] == 0 { out[start + 1] += out[start]; continue }
                var code: UInt32 = 0
                for end in start..<min(start + 6, letters.count) {
                    guard letters[end] > 0 else { break }
                    code = code << 5 | letters[end]
                    guard syllablePrefix[code] != nil else { break }
                    let p = (1 - q) * (syllable[code] ?? 0) + (end - start < 2 ? q * (initial[code] ?? 0) : 0)
                    if p > 0 { out[end + 1] += out[start] * p }
                }
            }
            return out
        }

        /// The chance of an input that begins with the letters, then `next`.
        func prefix(_ letters: [UInt32], _ ends: [Double], _ q: Double, next: UInt32?) -> Double {
            let count = letters.count + (next == nil ? 0 : 1)
            if next == nil, letters.last == 0 { return ends[letters.count] }
            var sum = 0.0
            for start in max(0, count - 6)..<count where ends[start] > 0 {
                var code: UInt32 = 0, whole = true
                for i in start..<count {
                    let c = i < letters.count ? letters[i] : next!
                    if c == 0 { whole = false; break }
                    code = code << 5 | c
                }
                guard whole else { continue }
                sum += ends[start] * ((1 - q) * (syllablePrefix[code] ?? 0) + (count - start < 3 ? q * (initialPrefix[code] ?? 0) : 0))
            }
            return sum
        }
    }

    private static let counted: Table = {
        var weights = Dictionary(uniqueKeysWithValues: PinyinSpellingCorrection.syllables.map { ($0, 1.0) })
        for item in counts.split(separator: ",") {
            let pair = item.split(whereSeparator: \.isWhitespace)
            if pair.count == 2, let n = Double(pair[1]) { weights[String(pair[0]), default: 1] += n }
        }
        return Table(weights)
    }()

    /// Syllable counts in 4,122 syllables of Tatoeba sentences (CC BY 2.0 FR).
    private static let counts = """
        a 2, ai 2, an 7, ao 1, ba 12, bai 12, ban 3, bang 6, bao 9, bei 13, ben 7, bi 11, bian 8, biao 4, bie 6,
        bin 1, bo 2, bu 79, cai 3, can 4, cang 1, cha 2, chang 8, chao 3, che 16, cheng 16, chi 17, chong 2,
        chou 3, chu 18, chuan 6, chuang 3, ci 8, cong 15, cu 1, cun 2, cuo 7, da 20, dai 9, dan 6, dang 5,
        dao 37, de 138, deng 3, di 8, dian 31, diao 4, ding 12, diu 1, dong 14, dou 19, du 16, duan 2, dui 6,
        dun 1, duo 18, e 1, eng 9, er 12, fa 19, fan 2, fang 7, fei 12, fen 7, feng 4, fou 2, fu 19, gai 8,
        gan 11, gang 2, gao 15, ge 48, gei 12, gen 6, geng 4, gong 24, gou 5, gu 4, gua 2, guan 4, guo 49,
        hai 18, han 3, hao 26, he 19, hei 1, hen 39, heng 1, hong 3, hou 15, hu 5, hua 18, huai 2, huan 19,
        huang 2, hui 32, hun 4, huo 7, ji 32, jia 18, jian 14, jiang 3, jiao 11, jie 19, jin 16, jing 20, jiu 9,
        ju 11, jue 8, ka 6, kai 21, kan 18, kao 4, ke 19, ken 8, kong 4, ku 3, kua 1, kuai 2, kuang 1, kun 4,
        la 4, lai 37, lan 4, lang 3, lao 11, le 90, lei 4, leng 1, li 42, lia 1, lian 3, liang 10, liao 2,
        lie 1, ling 4, liu 6, long 1, lu 9, luan 2, lun 3, luo 2, lv 10, ma 38, mai 10, man 1, mang 8, mao 5,
        me 34, mei 41, men 49, meng 1, mi 3, ming 13, mo 3, mu 35, na 43, nai 7, nan 18, nao 4, ne 3, neng 13,
        ni 82, nian 13, nin 12, nuo 1, nv 5, pa 4, pai 1, pan 2, pao 1, pen 1, peng 8, pi 1, pian 1, pin 1,
        ping 4, po 2, pu 1, qi 27, qia 1, qian 17, qiang 2, qiao 1, qie 4, qin 8, qing 17, qiu 9, qu 36, quan 1,
        que 4, ran 5, rang 4, rao 2, re 1, ren 35, reng 5, ri 6, rong 5, ru 5, ruan 1, sa 3, san 4, sang 1,
        se 2, sen 1, sha 1, shan 3, shang 34, shao 6, she 4, shen 24, sheng 10, shi 158, shou 20, shu 15,
        shua 1, shuang 2, shui 11, shuo 21, si 12, su 6, suan 4, sui 2, suo 3, ta 116, tai 13, tan 6, tang 34,
        tao 1, ti 11, tian 25, tiao 3, tie 1, ting 8, tong 15, tou 1, tu 6, tuan 1, tun 1, wai 4, wan 19,
        wang 11, wei 12, wen 15, wo 187, wu 19, xi 47, xia 17, xian 15, xiang 42, xiao 15, xie 15, xin 25,
        xing 12, xiong 1, xiu 2, xu 8, xuan 1, xue 14, xun 7, ya 3, yan 21, yang 12, yao 33, ye 8, yi 94, yin 6,
        ying 18, yong 7, you 62, yu 27, yuan 15, yue 9, yun 2, zai 59, zao 10, zen 5, zha 2, zhai 5, zhan 2,
        zhang 9, zhao 16, zhe 75, zhen 16, zheng 10, zhi 50, zhong 19, zhou 7, zhu 12, zhuan 4, zhuang 1, zi 36,
        zong 5, zou 3, zu 1, zui 7, zun 2, zuo 32
        """
}
