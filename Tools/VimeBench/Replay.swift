import Foundation
@testable import VimeCore

struct Frame: Codable {
    let ms: Double
    let leadLength: Int
    let ids: [Int] // zero denotes the target. Other identities last one case only.
}

struct Trace: Codable {
    let variant, layout: String
    let group, context, chars: Int
    let keys: [[Frame]]
    let pending: Bool
}

struct Sample {
    let word: String
    let reading, contexts: [String]

    init(_ line: Substring) {
        let fields = line.split(separator: " ").map(String.init)
        precondition(fields.count >= 5 && fields[0].count == fields.count - 3)
        word = fields[0]
        reading = Array(fields.dropFirst().dropLast(2))
        contexts = Array(fields.suffix(2))
    }

    var inputs: [(String, String)] {
        let full = reading.joined()
        let initials = String(reading.map { $0.first! })
        let digits = Dictionary(uniqueKeysWithValues: zip("abcdefghijklmnopqrstuvwxyz", "22233344455566677778889999"))
        var typo = Array(full)
        let end = typo.count - 1
        if let i = (1...end).reversed().first(where: { typo[$0] != typo[$0-1] }) {
            typo.swapAt(i-1, i)
        }
        return [("full", full), ("initials", initials), ("mixed", reading[0] + String(initials.dropFirst())),
                ("typo", String(typo)), ("ninekey", String(full.map { digits[$0]! })),
                ("flypy", reading.map { ShuangpinScheme.flypy.code(for: $0)! }.joined())]
    }
}

@main @MainActor struct Replay {
    static func main() throws {
        let argv = CommandLine.arguments
        let variant = argv[1]
        precondition(["V0","V1","V2","V3","V4","V5","V6","V7"].contains(variant))
        let env = ProcessInfo.processInfo.environment
        let res = URL(fileURLWithPath: env["VIME_RESOURCES"]!)
        let samples = try String(contentsOfFile: argv[2], encoding: .utf8)
            .split(separator: "\n").filter { !$0.hasPrefix("#") }.map(Sample.init)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        let engine = RimeEngine(data: res.appendingPathComponent("RimeData.bundle"), userDirectory: root,
                                resetRequests: .init(defaults: UserDefaults(suiteName: UUID().uuidString)!),
                                permitsLearning: false)
        typealias Worker = JapaneseCandidateWorker
        Worker.LanguageModelStorage.testBundle = Bundle(url: res)!
        let bundle = Bundle(url: res)!
        let exclusions = LearningExclusionList(bundle: bundle)
        let session = ChineseInputSession(engine: engine, exclusions: exclusions, exclusionsApply: { true },
            blocklist: LearningExclusionList(bundle: bundle, resource: "PredictionBlocklist"),
            userDictionary: ChineseUserDictionaryStore(directory: root, defaults: UserDefaults(suiteName: UUID().uuidString)!))
        session.sentMessageProvider = { nil }
        session.updateIntelligence(ranking: .engine, suggestionsEnabled: false)
        session.setChineseLanguageModel(variant != "V0")
        if variant != "V0" {
            let storage = Worker.LanguageModelStorage.shared
            precondition(Worker.modelQueue.sync { storage.chineseModel != nil })
        }
        if variant == "V2" {
            for item in samples {
                for _ in 0..<3 {
                    ChinesePersonalRankingCache.shared.record(prevText: item.contexts[0], committed: item.word,
                                                              exclusionsActive: true, exclusionList: exclusions)
                }
            }
        }
        let gap = Double(env["BENCH_KEY_MS"] ?? "40")!
        let wait = Double(env["BENCH_FINAL_MS"] ?? "150")!
        precondition(gap > 0 && wait > 0)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let groups = env["BENCH_REVERSE"] == "1" ? Array(samples.indices.reversed()) : Array(samples.indices)
        for group in groups {
            let item = samples[group]
            for (context, prefix) in item.contexts.enumerated() {
                for (layout, input) in item.inputs {
                    if let only = env["BENCH_LAYOUT"], !only.split(separator: ",").contains(Substring(layout)) { continue }
                    session.reset(preservingContext: false)
                    session.leftContextProvider = { prefix }
                    session.setChineseLayout(layout == "ninekey" ? .nineKey : layout == "flypy" ? .shuangpin : .fullPinyin)
                    var identities = [item.word: 0]
                    var keys = [[Frame]]()
                    for (offset, letter) in input.enumerated() {
                        var frames = [Frame]()
                        let begin = ProcessInfo.processInfo.systemUptime
                        func elapsed() -> Double { (ProcessInfo.processInfo.systemUptime - begin) * 1000 }
                        func sample() {
                            guard session.candidatesAreCurrent else { return }
                            let ids = session.stripPresentations.prefix(20).map { candidate -> Int in
                                if let id = identities[candidate.text] { return id }
                                let id = identities.count
                                identities[candidate.text] = id
                                return id
                            }
                            if ids != frames.last?.ids && (!ids.isEmpty || !frames.isEmpty) {
                                frames.append(Frame(ms: elapsed(), leadLength: session.stripPresentations.first?.text.count ?? 0, ids: ids))
                            }
                        }
                        session.onCandidatesChange = { sample() }
                        let edits = session.type(String(letter))
                        precondition(edits.isEmpty)
                        sample()
                        let deadline = offset+1 == input.count ? wait : gap
                        while elapsed() < deadline {
                            CFRunLoopRunInMode(.defaultMode, max(0, deadline - elapsed()) / 1000, true)
                        }
                        sample()
                        session.onCandidatesChange = nil
                        keys.append(frames)
                    }
                    let trace = Trace(variant: variant, layout: layout, group: group, context: context,
                                      chars: item.word.count, keys: keys,
                                      pending: !session.candidatesAreCurrent || session.hasPendingGeneration)
                    FileHandle.standardOutput.write(try encoder.encode(trace) + Data([10]))
                }
            }
        }
        session.reset(preservingContext: false)
        RimeEngine.closeUserDictionaries()
    }
}
