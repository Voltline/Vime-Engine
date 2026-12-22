import Foundation
@testable import VimeCore

/// Independent, isolated histories. Measure both sides of a topic change and cold reload.
@main struct Retention {
    typealias Cache = ChinesePersonalRankingCache

    static func main() throws {
        let words = try String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8)
            .split(separator: "\n").filter { !$0.hasPrefix("#") }.map { String($0.split(separator:" ")[0]) }
        let digits = Array("零一二三四五六七八九")
        func pair(_ i:Int) -> (String,String) {
            let k = i / words.count
            return (String([digits[k/10],digits[k%10]]),words[i%words.count])
        }
        print("policy,incoming,mode,day,old,new,writes,mean_us,p99_us,max_us")
        for size in [129,240] {
            for mode in ["continuous","restart","noise"] {
                for policy in ["base","recent","compact"] {
                    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                    try FileManager.default.createDirectory(at:root,withIntermediateDirectories:false)
                    func make() -> Cache {
                        let c = Cache(directory:mode == "restart" ? root : nil)
                        c.adaptiveAdmission = policy != "base"
                        c.compactTrim = policy == "compact"
                        return c
                    }
                    var cache = make()
                    var samples = [Double]()
                    for day in 0..<33 {
                        let incoming = (15..<30).contains(day)
                        let start = incoming ? 1200 + (mode == "noise" ? (day-15)*size : 0) : 0
                        let count = incoming ? size : 900
                        for j in 0..<count {
                            let (x,y) = pair(start+(j+37*day)%count)
                            let now = Date(timeIntervalSince1970:Double(1700000000+day*86400+j))
                            let t = DispatchTime.now().uptimeNanoseconds
                            cache.record(prevText:x,committed:y,now:now,exclusionsActive:false)
                            if incoming { samples.append(Double(DispatchTime.now().uptimeNanoseconds-t)/1000) }
                        }
                        if mode == "restart" {
                            cache.flushSynchronously()
                            cache = make()
                        }
                        if [14,16,29,30,32].contains(day) {
                            let now = Date(timeIntervalSince1970:Double(1700000000+day*86400+1000))
                            func active(_ range: Range<Int>) -> Int {
                                range.filter { i in
                                    let (x,y) = pair(i)
                                    return cache.bonus(prevText:x,candidate:y,now:now)>0
                                }.count
                            }
                            let times = samples.sorted()
                            let mean = times.reduce(0,+)/Double(max(times.count,1))
                            let tail = times.isEmpty ? 0 : times[times.count*99/100]
                            print("\(policy),\(size),\(mode),\(day-14),\(active(0..<900)),\(active(1200..<(1200+size))),\(times.count),\(mean),\(tail),\(times.last ?? 0)")
                            samples.removeAll(keepingCapacity:true)
                        }
                    }
                }
            }
        }
    }
}
