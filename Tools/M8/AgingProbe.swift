import Foundation
@testable import VimeCore

/// Isolated, deterministic workloads. No personal input or candidate strings in output.
@main struct AgingProbe {
    static func paths(_ data: URL, root: URL) throws {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        func engine(_ trace: Bool) -> RimeEngine {
            RimeEngine(data: data, userDirectory: root, resetRequests: .init(defaults: defaults),
                       traceCorrections: trace)
        }
        let control = engine(false), experiment = engine(true)
        defer { RimeEngine.closeUserDictionaries() }
        var rules = 0, runtime = 0
        var menus = 0, corrected = 0, traced = 0, multi = 0, same = 0, different = 0, unknown = 0
        for line in try String(contentsOfFile: "Tools/M8/holdout.tsv", encoding: .utf8).split(separator: "\n") {
            let units = line.split(separator: " ").dropFirst().map(String.init)
            let full = units.joined()
            var swap = Array(full)
            var j = swap.count / 2
            while swap[j] == swap[j + 1] { j += 1 }
            swap.swapAt(j, j + 1)
            let mixed = units.enumerated().map { $0.offset.isMultiple(of: 2) ? $0.element : String($0.element.prefix(1)) }.joined()
            for keys in [full, mixed, String(units.compactMap(\.first)), String(full.prefix(j) + full.dropFirst(j + 1)), String(swap)] {
                let a = control.sendAndWait(.setInput(keys))
                let b = experiment.sendAndWait(.setInput(keys))
                precondition(!a.candidates.isEmpty && a.candidates.allSatisfy { $0.correctionPath == nil })
                var stripped = b.candidates
                for i in stripped.indices { stripped[i].correctionPath = nil }
                precondition(a.candidates == stripped && a.preedit == b.preedit, "tracing changed menu")
                let marked = b.candidates.filter { $0.correction && $0.coversInput }
                let traces = marked.compactMap(\.correctionPath)
                for path in traces {
                    for edge in path.split(separator: ";") {
                        let values = edge.split(separator: ":").compactMap { Int($0) }
                        precondition(values.count == 5 && (0...1).contains(values[4]) && values[0] >= 0 && values[0] < values[1] && values[1] <= keys.count)
                        if values[4] == 0 { rules += 1 } else { runtime += 1 }
                    }
                }
                menus += 1
                corrected += marked.count
                traced += traces.count
                if marked.count > 1 {
                    multi += 1
                    if traces.count != marked.count { unknown += 1 }
                    else if Set(traces).count == 1 { same += 1 }
                    else { different += 1 }
                }
                _ = control.sendAndWait(.clear)
                _ = experiment.sendAndWait(.clear)
            }
        }
        print("menus=\(menus) corrected=\(corrected) traced=\(traced) multi=\(multi) same=\(same) different=\(different) unknown=\(unknown) ruleEdges=\(rules) runtimeEdges=\(runtime)")
        precondition(traced > 0 && multi == same + different + unknown)
    }

    static func cache(_ capacity: ChinesePersonalRankingCache.Capacity, root: URL, noise: Int) throws {
        let parameters = ChinesePersonalRankingCache.Parameters(capacity: capacity)
        func open() -> ChinesePersonalRankingCache { .init(directory: root, parameters: parameters) }
        var cache = open()
        var rng: UInt64 = 52891
        func draw(_ n: Int) -> Int {
            rng = rng &* 6364136223846793005 &+ 1
            return Int((rng >> 32) % UInt64(n))
        }
        var hits = 0, eligible = 0, peak = 0, lostTrials = 0
        var seen = [Int: Int]()
        var latencies = [Double]()
        let digits = Array("零一二三四五六七八九十百千万两亿")
        for i in 0..<45000 {
            let noisy = draw(100) < noise
            let id = noisy ? 10000 + i : (draw(100) < 25 ? draw(64) : draw(1800) + (i < 22500 ? 64 : 964))
            // Numeric Han identifiers avoid the sentence-prefix bonus.
            let context = String([digits[id >> 12], digits[(id >> 8) & 15]])
            let candidate = String([digits[(id >> 4) & 15], digits[id & 15]])
            let at = Date(timeIntervalSince1970: 1700000040 + Double(i) * 345.6)
            if seen[id, default: 0] >= 2 && i >= 7500 {
                eligible += 1
                if cache.bonus(prevText: context, candidate: candidate, now: at) > 0 { hits += 1 }
            }
            seen[id, default: 0] += 1
            let start = ProcessInfo.processInfo.systemUptime
            cache.record(prevText: context, committed: candidate, now: at, exclusionsActive: false)
            latencies.append((ProcessInfo.processInfo.systemUptime - start) * 1e6)
            if i % 7500 == 7499 {
                cache.flushSynchronously()
                let file = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).first!
                peak = max(peak, try Data(contentsOf: file).count)
                let loaded = open()
                precondition(loaded.entryCount == cache.entryCount && peak <= 524288)
                lostTrials += cache.trialCount - loaded.trialCount
                cache = loaded
            }
        }
        latencies.sort()
        print("noise=\(noise) mode=\(capacity.rawValue) hits=\(hits)/\(eligible) main=\(cache.entryCount) trials=\(cache.trialCount) lost=\(lostTrials) bytes=\(peak) p99us=\(Int(latencies[44550]))")
    }

    static func main() throws {
        func directory() throws -> URL {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
            return url
        }
        if CommandLine.arguments.count == 2 {
            try paths(URL(fileURLWithPath: CommandLine.arguments[1]), root: directory())
        } else {
            for noise in [10, 65] {
                for capacity in [ChinesePersonalRankingCache.Capacity.standard, .double, .probation] {
                    let root = try directory()
                    defer { try? FileManager.default.removeItem(at: root) }
                    try cache(capacity, root: root, noise: noise)
                }
            }
        }
    }
}
