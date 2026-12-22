import Foundation
@testable import VimeCore

/// Synthetic history only. Prevents conflating cache admission with actual rank changes.
@main struct CacheStudy {
    typealias Cache = ChinesePersonalRankingCache

    static func main() throws {
        let bundle = Bundle(path: ProcessInfo.processInfo.environment["VIME_RESOURCES"]!)!
        let exclusions = LearningExclusionList(bundle: bundle)
        let words = try String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8)
            .split(separator: "\n").filter { !$0.hasPrefix("#") }.map { String($0.split(separator: " ")[0]) }
        let digits = Array("零一二三四五六七八九")
        func pair(_ i: Int) -> (String, String) {
            let k = i / words.count
            return (String([digits[k / 10],digits[k % 10]]),words[i % words.count])
        }
        func date(_ day: Int) -> Date { Date(timeIntervalSince1970: Double(1700000000+day*86400)) }
        let test = Cache(directory: nil)
        for i in 1...2 {
            test.recordNegative(prevText: "先喝", input: "kafei", rejected: "咖啡", weight: Cache.Policy.undoWeight,
                                now: date(i), exclusionsActive: true, exclusionList: exclusions)
            let value = test.penalty(prevText: "先喝", input: "kafei", candidate: "咖啡", now: date(i))
            precondition(i == 1 ? value == 0 : value > 0)
        }
        test.clearPenalty(prevText: "先喝", input: "kafei", candidate: "咖啡")
        precondition(test.penalty(prevText: "先喝", input: "kafei", candidate: "咖啡", now: date(2)) == 0)
        print("history,new_pairs,order,day,old_active,new_active")
        for n in [0,600,900,1024] {
            for size in [96,124,125,128,129,240,540] {
                for step in [0,37] {
                    let cache = Cache(directory:nil)
                    for day in 0..<30 {
                        let warm = day < 15
                        let start = warm ? 0 : 1200
                        let count = warm ? n : size
                        for j in 0..<count {
                            let (context,text) = pair(start + (j+day*step)%count)
                            cache.record(prevText:context,committed:text,now:date(day),
                                         exclusionsActive:true,exclusionList:exclusions)
                        }
                        func active(_ ids: Range<Int>) -> Int {
                            ids.filter { i in
                                let (context,text) = pair(i)
                                return cache.bonus(prevText:context,candidate:text,now:date(day)) > 0
                            }.count
                        }
                        if [14,15,16,17,21,29].contains(day) {
                            print("\(n),\(size),\(step),\(day-14),\(active(0..<n)),\(active(1200..<(1200+size)))")
                        }
                    }
                }
            }
        }
    }
}
