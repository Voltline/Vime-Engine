import Foundation
@testable import VimeCore

@main struct M8Replay {
    @MainActor static func main() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        let user = URL(fileURLWithPath: CommandLine.arguments[2]).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: user, withIntermediateDirectories: false)
        let model = try ChineseLanguageModel(bundle: Bundle(url: root)!)
        let storage = JapaneseCandidateWorker.LanguageModelStorage.shared
        _ = try model.scores(context: "", candidates: ["早餐", "出门"])
        JapaneseCandidateWorker.modelQueue.sync { storage.useChinese(model) }
        let engine = RimeEngine(data: root.appendingPathComponent("RimeData.bundle"), userDirectory: user,
                                permitsLearning: false)
        let input = ChineseInputSession(engine: engine)
        input.leftContextProvider = { "" }
        input.setChineseLanguageModel(true)
        func settle() async throws {
            for _ in 0..<1000 {
                if input.candidatesAreCurrent { return }
                try await Task.sleep(for: .milliseconds(2))
            }
            throw NSError(domain: "SessionTimeout", code: 1)
        }
        var sample = 0
        let arms: [ChineseSearchBudget] = [.standard, .reusePool, .rescoreTail]
        while let line = readLine() {
            let row = line.split(separator: " ").map(String.init)
            let goal = row[2]
            var measurements = [[Int]](repeating: [], count: arms.count)
            var leads = [String](repeating: "", count: arms.count)
            for j in arms.indices {
                let i = (j + sample) % arms.count
                input.reset(preservingContext: false)
                try await settle()
                input.publicSearchBudget = arms[i]
                for c in row[1] {
                    _ = input.type(String(c))
                    try await Task.sleep(for: .milliseconds(12))
                }
                let start = ProcessInfo.processInfo.systemUptime
                try await settle()
                repeat {
                    try await Task.sleep(for: .milliseconds(3))
                } while input.hasPendingGeneration && ProcessInfo.processInfo.systemUptime-start < 1
                let micros = Int((ProcessInfo.processInfo.systemUptime-start)*1e6)
                try await Task.sleep(for: .milliseconds(60))
                precondition(input.raw == row[1])
                if row[0].hasPrefix("early-") || row[0].hasPrefix("late-") || row[0].hasPrefix("scatter-") {
                    precondition(input.scheduledSearchBudget == arms[i], "unexpected search budget for "+row[0])
                }
                let menu = input.stripPresentations
                leads[i] = menu.first?.text ?? ""
                measurements[i] = [(menu.firstIndex { $0.text == goal } ?? -1)+1, micros,
                                   input.hasPendingGeneration ? 1:0,
                                   menu.prefix(3).contains { $0.source == .typoCorrection && $0.text == goal } ? 1:0]
            }
            print(row[0], measurements.flatMap{$0}.map(String.init).joined(separator:" "),
                  leads[0] == leads[1] ? 0:1, leads[0] == leads[2] ? 0:1)
            fflush(stdout)
            sample += 1
        }
        input.reset(preservingContext:false)
        JapaneseCandidateWorker.modelQueue.sync { storage.release() }
    }
}
