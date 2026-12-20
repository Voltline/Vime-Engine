import Foundation
@testable import VimeCore

@main struct SessionReplay {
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
        if CommandLine.arguments.last == "nine" { input.setChineseLayout(.nineKey) }
        input.setChineseLanguageModel(true)
        func settle() async throws {
            for _ in 0..<500 {
                if input.candidatesAreCurrent { return }
                try await Task.sleep(for: .milliseconds(5))
            }
            throw NSError(domain: "SessionTimeout", code: 1)
        }
        while let line = readLine() {
            let row = line.split(separator: " ").map(String.init)
            input.reset(preservingContext: false)
            try await settle()
            input.leftContextProvider = { row[3] }
            for c in row[1] {
                _ = input.type(String(c))
                try await Task.sleep(for: .milliseconds(22))
            }
            try await settle()
            let initial = input.stripPresentations.first?.text
            var last = initial, changes = 0
            for _ in 0..<60 {
                try await Task.sleep(for: .milliseconds(10))
                let lead = input.stripPresentations.first?.text
                if last != lead { changes += 1 }
                last = lead
            }
            let final = input.stripPresentations
            let flags = [initial == row[2], last == row[2], final.prefix(5).contains { $0.text == row[2] },
                         final.first?.source == .typoCorrection, initial == row[2] && last != row[2],
                         input.hasGeneratedCandidate, input.hasPendingGeneration, input.raw == row[1]]
            print(row[0], flags.map { $0 ? "1" : "0" }.joined(separator: " "), changes)
        }
        input.reset(preservingContext: false)
        JapaneseCandidateWorker.modelQueue.sync { storage.release() }
    }
}
