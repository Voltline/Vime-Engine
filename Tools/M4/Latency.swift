import Foundation
@testable import VimeCore

@main @MainActor struct Latency {
    static func main() throws {
        let env = ProcessInfo.processInfo.environment
        guard let output = env["VIME_M4_CSV"] else { throw Failure.config }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let japanese = env["M4_LANGUAGE"] == "ja"
        let traces: [(String, ChineseKeyboardLayout, String)] = japanese ? [
            ("romaji", .fullPinyin, "kyouhaiitenkidesune"),
            ("kana", .fullPinyin, "きょうはいいてんきですね")
        ] : [
            ("short", .fullPinyin, "nihao"),
            ("long55", .fullPinyin, "womenjintianxiawuqukafeitingtantanzhegexiangmudejinzhan"),
            ("long60", .fullPinyin, "zhegewentiwomenyijingtaolunlehenjiulekeshihaishimeiyoujieguo"),
            ("nine", .nineKey, "64426744543"),
            ("flypy", .shuangpin, "nihcuijp")
        ]
        let session: any KeyboardInputSession
        #if canImport(VimeNative)
        let dictionary = URL(fileURLWithPath: try required(env["VIME_TEST_PACK"]))
        let engine = try NativeEngine(dictionary: dictionary, privateCache: root, eventIDs: { 1 })
        session = NativeInputSession(language: japanese ? .japanese : .chinese, engine: engine)
        #else
        if japanese {
            session = KeyboardSession(asynchronousCandidates: true, memoryDirectoryURL: root, permitsLearning: false)
        } else {
            let data = URL(fileURLWithPath: try required(env["VIME_RIME_DATA"]))
            session = ChineseInputSession(engine: RimeEngine(data: data, userDirectory: root, permitsLearning: false))
        }
        #endif
        session.updateIntelligence(ranking: .engine, suggestionsEnabled: true)
        session.setChineseLanguageModel(false)
        defer { session.onCandidatesChange = nil }
        var csv = "round,trace,operation,step,sync_us,current_us,read_us,count,rime_us\n"
        func now() -> Double { ProcessInfo.processInfo.systemUptime }
        var snapshots = ""
        var published: Double?
        session.onCandidatesChange = {
            if published == nil && session.candidatesAreCurrent { published = now() }
        }
        func settle() throws {
            let deadline = now() + 5
            while !session.candidatesAreCurrent {
                guard now() < deadline else { throw Failure.timeout }
                CFRunLoopRunInMode(.defaultMode, 0.01, true)
            }
        }
        let rounds = Int(env["M4_ROUNDS"] ?? "") ?? 3
        guard rounds > 0 else { throw Failure.config }
        for round in 0...rounds {
            for (name, layout, keys) in traces where env["M4_TRACE"] == nil || name == env["M4_TRACE"] {
                session.reset(preservingContext: false)
                if !japanese { session.setChineseLayout(layout, shuangpin: .flypy) }
                try settle()
                for deleting in [false, true] {
                    for (index, key) in keys.enumerated() {
                        if deleting && !session.isComposing { break }
                        let letter = String(key)
                        published = nil
                        let start = now()
                        let edits = deleting ? session.backspace() : session.type(letter)
                        let sync = now()
                        let immediate = session.candidatesAreCurrent
                        try settle()
                        // Never use the polling wake-up time as the publication time.
                        let ready = immediate ? sync : try required(published)
                        let before = now()
                        let strip = session.stripPresentations
                        let count = strip.prefix(5).reduce(0) { $0 + ($1.text.isEmpty ? 0 : 1) }
                        let read = now() - before
                        if !deleting && name == "short" && index == 4 && !strip.contains(where: { $0.text == "你好" }) { throw Failure.composition }
                        if env["M4_SNAPSHOT"] != nil {
                            let row = [session.markedText?.text ?? "", String(session.markedText?.selectedRange.location ?? -1)]
                                + strip.map { $0.text }
                            snapshots += try JSONEncoder().encode(row).base64EncodedString() + "\n"
                        }
                        guard edits.isEmpty else { throw Failure.commit }
                        #if canImport(VimeNative)
                        let core = ""
                        #else
                        var core = ""
                        if !japanese {
                            // Read the existing command timer after measuring publication.
                            let state = try required(Mirror(reflecting: session).descendant("state") as? RimeState)
                            let d = state.duration.components
                            core = String(Double(d.seconds) * 1e6 + Double(d.attoseconds) / 1e12)
                        }
                        #endif
                        let op = deleting ? "delete" : "type"
                        csv += "\(round),\(name),\(op),\(index + 1),\((sync-start)*1e6),\((ready-start)*1e6),\(read*1e6),\(count),\(core)\n"
                    }
                    guard session.isComposing != deleting else { throw Failure.composition }
                }
            }
        }
        if let path = env["M4_SNAPSHOT"] {
            try snapshots.write(toFile: path, atomically: true, encoding: .utf8)
        }
        try csv.write(toFile: output, atomically: true, encoding: .utf8)
    }

    private static func required<T>(_ value: T?) throws -> T {
        guard let value else { throw Failure.config }
        return value
    }
    private enum Failure: Error { case timeout, config, commit, composition }
}
