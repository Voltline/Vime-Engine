import Foundation
@testable import VimeCore

@main struct Pool {
    static func main() throws {
        let model = try ChineseLanguageModel(bundle: Bundle(path: CommandLine.arguments[1])!)
        while let row = readLine() {
            let fields = row.split(separator: " ").map(String.init)
            let (kind, goal, context) = (fields[0], fields[1], fields[2])
            let i = fields.firstIndex(of: "|")!
            let a = Array(fields[3..<i]), b = Array(fields[(i+1)...])
            var all = a
            for word in b where !all.contains(word) { all.append(word) }
            let scores = all.isEmpty ? [] : try model.scores(context: context, candidates: all)
            let values = Dictionary(uniqueKeysWithValues: zip(all,scores))
            func rank(_ pool: [String]) -> [String] {
                pool.sorted { values[$0]! > values[$1]! }
            }
            let old = rank(a), new = rank(b)
            // Preserve the model winner, let new sentences compete below it.
            let fixed = Array(old.prefix(1)) + new.filter { $0 != old.first }
            let flags = [a != b, a.contains(goal), b.contains(goal), old.first == goal, new.first == goal,
                         old.prefix(5).contains(goal), new.prefix(5).contains(goal),
                         old.first == goal && new.first != goal, old.prefix(5).contains(goal) && !new.prefix(5).contains(goal),
                         old.first != new.first, fixed.prefix(5).contains(goal),
                         old.prefix(5).contains(goal) && !fixed.prefix(5).contains(goal)]
            print(kind, flags.map { $0 ? "1" : "0" }.joined(separator: " "))
        }
    }
}
