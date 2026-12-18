import Foundation
import CryptoKit
@testable import VimeCore

@main @MainActor struct Motion {
    static func main() throws {
        let env = ProcessInfo.processInfo.environment
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let data = URL(fileURLWithPath: env["VIME_RIME_DATA"]!)
        let session = ChineseInputSession(engine: RimeEngine(data: data, userDirectory: root, permitsLearning: false))
        typealias Worker = JapaneseCandidateWorker
        Worker.LanguageModelStorage.testBundle = Bundle(path: env["M4_MODEL_BUNDLE"]!)!
        session.updateIntelligence(ranking: .engine, suggestionsEnabled: false)
        session.setChineseLanguageModel(true)
        let storage = Worker.LanguageModelStorage.shared
        let loaded = Worker.modelQueue.sync { storage.chineseModel != nil }
        precondition(loaded)
        let map = Dictionary(uniqueKeysWithValues: zip("abcdefghijklmnopqrstuvwxyz", "22233344455566677778889999"))
        let lines = try String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8).split(separator: "\n")
        let pairs = lines.count > 24
        func now() -> Double { ProcessInfo.processInfo.systemUptime }
        for (id, line) in (["nihao nihap 你好"] + lines.map(String.init)).enumerated() {
            let fields = line.split(separator: " ").map(String.init)
            for nine in [false,true] {
                if id > 24 && nine { continue }
                for typo in [false,true] {
                    session.reset(preservingContext: false)
                    session.setChineseLayout(nine ? .nineKey : .fullPinyin, shuangpin: .flypy)
                    let letters = fields[typo ? 1 : 0]
                    let input = nine ? String(letters.map { map[$0]! }) : letters
                    var frames = [[String]]()
                    var times = [Double]()
                    let t = now()
                    func sample() {
                        guard session.candidatesAreCurrent else { return }
                        let list = session.stripPresentations.prefix(5).map { $0.text }
                        if !list.isEmpty && list != frames.last {
                            frames.append(list)
                            times.append((now() - t) * 1000)
                        }
                    }
                    session.onCandidatesChange = { sample() }
                    let edits = session.type(input)
                    precondition(edits.isEmpty)
                    sample()
                    while now() - t < 0.4 {
                        CFRunLoopRunInMode(.defaultMode, max(0, t + 0.4 - now()), true)
                    }
                    sample()
                    session.onCandidatesChange = nil
                    precondition(!frames.isEmpty && session.candidatesAreCurrent)
                    if id == 0 { continue }
                    let ranks = frames.map { frame in frame.firstIndex(of: fields[2]).map { $0 + 1 } ?? 0 }
                    func hash(_ values: [String]) -> String {
                        SHA256.hash(data: try! JSONEncoder().encode(values)).prefix(12).map { String(format:"%02x", $0) }.joined()
                    }
                    let final = session.stripPresentations
                    var selected = -1
                    let corrections = final.prefix(5).indices.filter { final[$0].source == .typoCorrection }
                    if let index = pairs ? corrections.last : corrections.first {
                        let candidate = final[index]
                        let token = candidate.selectionToken!
                        precondition(token.index == index)
                        var received = [KeyboardEdit]()
                        session.onCommittedEdits = { received += $0.edits }
                        let immediate = session.chooseCandidate(token)
                        received += immediate
                        let deadline = now() + 1
                        while received.isEmpty && now() < deadline {
                            CFRunLoopRunInMode(.defaultMode, 0.005, true)
                        }
                        session.onCommittedEdits = nil
                        precondition(received.contains(.insert(candidate.text)))
                        selected = index
                    }
                    let row: [String:Any] = ["id":id,"nine":nine,"typo":typo,"ranks":ranks,"times":times,
                        "selected":selected,
                        "frames":frames.map { frame in frame.map { hash([$0]) } },
                        "tail":hash(final.dropFirst(5).map { $0.text }),
                        "leadChanged":frames.first!.first != frames.last!.first]
                    print(String(decoding: try JSONSerialization.data(withJSONObject: row), as: UTF8.self))
                }
            }
        }
    }
}
