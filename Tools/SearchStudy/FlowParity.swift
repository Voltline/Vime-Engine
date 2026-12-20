@testable import VimeCore


@main struct Parity {
    static func main() {
        var seed: UInt64 = 410
        func next(_ n: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1
            return Int(seed >> 32) % n
        }
        typealias R = ChineseCandidateRanking
        for _ in 0..<10000 {
            let n = next(90), m = next(min(n,20)+1)
            var rows = [RimeCandidate]()
            for i in 0..<n {
                var c = RimeCandidate(text: "茶" + String(next(33)), comment: nil,
                                      coversInput: next(10) > 0, userPhrase: next(9) == 0, sentence: i < m)
                c.initials = i >= m && next(6) == 0
                rows.append(c)
            }
            let cap = next(17)
            let a = LegacyRanking.slots(rows, sentenceLimit: cap) { $0 != "茶1" }
            let b = R.slots(rows, sentenceLimit: cap) { $0 != "茶1" }
            precondition(a.sentences == b.sentences && a.others == b.others && a.initials == b.initials)
            let scores = a.all.map { _ in Double(next(5)) }
            let personal = [next(n+1):Double(next(2))]
            let kept = [next(m+1):Double(next(3))]
            let expected = LegacyRanking.order(count: n,sentences: 0..<m,slots:a,scores:scores,kept:kept,personal:personal)
            let actual = R.order(count: n,sentences: 0..<m,slots:b,scores:scores,kept:kept,personal:personal)
            precondition(expected == actual)
        }
        print("10000 matched")
    }
}
