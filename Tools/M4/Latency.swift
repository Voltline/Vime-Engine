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
        var traces: [(String, ChineseKeyboardLayout, String)] = japanese ? [
            ("romaji", .fullPinyin, "kyouhaiitenkidesune"),
            ("kana", .fullPinyin, "きょうはいいてんきですね")
        ] : [
            ("short", .fullPinyin, "nihao"),
            ("long55", .fullPinyin, "womenjintianxiawuqukafeitingtantanzhegexiangmudejinzhan"),
            ("long60", .fullPinyin, "zhegewentiwomenyijingtaolunlehenjiulekeshihaishimeiyoujieguo"),
            ("nine", .nineKey, "64426744543"),
            ("flypy", .shuangpin, "nihcuijp")
        ]
        // Keep the standard M4 set unchanged unless the extended T9 run is requested.
        let nineSet = japanese ? nil : env["M7_NINE_SET"]
        if !japanese, env["M4_NINE_SET"] == "1" || nineSet == "primary", let index = traces.firstIndex(where: { $0.0 == "nine" }) {
            let inputs = [
                "64426744543", "54684268426749436426", "969426478", "887484826",
                "646484267426498", "92674264426", "9262674845426", "94394364",
                "9694482643242", "94484375426", "9674498374364", "9245426",
                "966369474244326", "6247484486", "7445426", "267247445426",
                "52432647445426", "94298543426", "946898786254", "9466498244743663",
                "94343744468", "546842692674264", "966367846649826", "96926787483426",
            ]
            traces.replaceSubrange(index...index, with: inputs.enumerated().map {
                (String(format: "n%02d", $0.offset), .nineKey, $0.element)
            })
        }
        if let nineSet {
            switch nineSet {
            case "primary":
                traces = traces.filter { $0.1 == .nineKey }
            case "model":
                traces = [
                    ("short9", .nineKey, "64426"),
                    ("long9", .nineKey, "546842694298784242326"),
                    ("mix9", .nineKey, "7464")
                ]
            case "held":
                let held = [
                    "64", "94", "742", "7464", "9464", "266", "526", "5468",
                    "926426", "94296", "9466426", "526742626", "64684269426", "9642624474326",
                    "546842694298784242326", "94686649663694675429426"
                ]
                traces = held.enumerated().map { ("h" + String($0.offset), .nineKey, $0.element) }
            default:
                throw Failure.config
            }
        }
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
        let withModel = env["M4_MODEL_BUNDLE"] != nil
        if let path = env["M4_MODEL_BUNDLE"] {
            typealias Worker = JapaneseCandidateWorker
            Worker.LanguageModelStorage.testBundle = try required(Bundle(path: path))
            let version = Worker.modelQueue.sync { () -> String? in
                let storage = Worker.LanguageModelStorage.shared
                return japanese ? storage.japaneseV6Model?.modelVersion : storage.chineseModel?.modelVersion
            }
            guard let version else { throw Failure.model }
            print("Loaded \(version)")
        }
        session.updateIntelligence(ranking: withModel && japanese ? .languageModel : .engine, suggestionsEnabled: true)
        session.setChineseLanguageModel(withModel && !japanese)
        defer { session.onCandidatesChange = nil }
        // Paced mode keeps the main queue running even if a session returns
        // synchronously. A late frame must not be credited to the next key.
        let paced = env["M4_PACED"] == "1"
        var csv = "round,trace,operation,step,sync_us,current_us,read_us,count,rime_us,updates,changes,last_change_us,overrun_us,first_changes\n"
        func now() -> Double { ProcessInfo.processInfo.systemUptime }
        var snapshots = ""
        var published: Double?
        session.onCandidatesChange = {
            if published == nil && session.candidatesAreCurrent { published = now() }
        }
        func pump(until deadline: Double) {
            while true {
                let remaining = deadline - now()
                if remaining <= 0 { return }
                CFRunLoopRunInMode(.defaultMode, remaining, true)
            }
        }
        func settle() throws {
            let deadline = now() + 5
            while !session.candidatesAreCurrent {
                guard now() < deadline else { throw Failure.timeout }
                CFRunLoopRunInMode(.defaultMode, 0.01, true)
            }
        }
        if let path = env["M4_EDIT_SNAPSHOT"] {
            guard !japanese else { throw Failure.config }
            var result = [[String]]()
            var committed = ""
            session.onCommittedEdits = { batch in
                for case .insert(let text) in batch.edits { committed += text }
            }
            defer { session.onCommittedEdits = nil }
            func capture() throws {
                try settle()
                let marked = session.markedText
                result.append([marked?.text ?? "", String(marked?.selectedRange.location ?? -1), committed]
                              + session.stripPresentations.prefix(5).map { $0.text })
            }
            for keys in ["nihaoshijie", "jtw", "jintianwh", "pipa", "nihoa", "woaichifan"] {
                session.reset(preservingContext: false)
                committed = ""
                try settle()
                for key in keys {
                    _ = session.type(String(key))
                    try capture()
                }
                if keys == "nihaoshijie" {
                    let text = try required(session.markedText?.text)
                    let end = try required(text.range(of: "hao")).upperBound
                    let offset = text.utf16.distance(from: text.startIndex, to: end)
                    _ = try required(session.moveCaret(toPreeditOffset: offset))
                    try capture()
                    _ = session.backspace()
                    try capture()
                    _ = session.type("i")
                    try capture()
                    for target in ["你还", "世界"] {
                        let token = try required(session.candidatePresentations.first { $0.text == target }?.selectionToken)
                        _ = session.chooseCandidate(token)
                        try capture()
                    }
                    guard !session.isComposing, committed == "你还世界" else { throw Failure.commit }
                }
            }
            try JSONEncoder().encode(result).write(to: URL(fileURLWithPath: path))
        }
        let rounds = Int(env["M4_ROUNDS"] ?? "") ?? 3
        guard rounds > 0 else { throw Failure.config }
        var cpuStart = clock()
        var wallStart = now()
        var peak = VimeLanguageModel.footprintMB()
        func reportModel() {
            guard withModel else { return }
            JapaneseCandidateWorker.modelQueue.sync {
                let storage = JapaneseCandidateWorker.LanguageModelStorage.shared
                if let m = japanese ? storage.japaneseV6Model?.batch : storage.chineseModel?.batch {
                    print("model predictions=\(m.predictions) prefix_s=\(m.prefixSeconds) scores_s=\(m.scoreSeconds) prefix_tokens=\(m.prefixTokensRun) reused=\(m.prefixesReused) row_tokens=\(m.scoreTokensRun) used=\(m.scoreTokensUsed)")
                }
            }
        }
        for round in 0...rounds {
            if round == 1 {
                reportModel()
                cpuStart = clock()
                wallStart = now()
            }
            for (name, layout, keys) in traces where env["M4_TRACE"] == nil || name == env["M4_TRACE"] {
                session.reset(preservingContext: false)
                if !japanese { session.setChineseLayout(layout, shuangpin: .flypy) }
                try settle()
                for deleting in [false, true] {
                    for (index, key) in keys.enumerated() {
                        if deleting && !session.isComposing { break }
                        let letter = String(key)
                        var updates = 0, changes = 0, firstChanges = 0
                        var lastChange: Double?
                        var previous: [String]?
                        if paced {
                            session.onCandidatesChange = {
                                guard session.candidatesAreCurrent else { return }
                                let timestamp = now()
                                if published == nil { published = timestamp }
                                guard let last = previous else { return }
                                updates += 1
                                let next = session.stripPresentations.prefix(5).map { $0.text }
                                if next.first != last.first { firstChanges += 1 }
                                if next != last {
                                    lastChange = timestamp
                                    changes += 1
                                    previous = next
                                }
                            }
                        }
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
                        var overrun = 0.0
                        if paced {
                            previous = strip.prefix(5).map { $0.text }
                            let pause = !deleting && index == keys.count - 1
                            let end = start + (pause ? 0.400 : 0.040)
                            overrun = max(0, now() - end)
                            pump(until: end)
                            if nineSet == "model", env["M4_SNAPSHOT"] != nil {
                                // Pair each first publication with the order just before the next key.
                                let settled = session.stripPresentations.map { $0.text }
                                snapshots += try JSONEncoder().encode(settled).base64EncodedString() + "\n"
                            }
                            previous = nil
                        }
                        let last = lastChange.map { String(($0 - start) * 1e6) } ?? ""
                        let op = deleting ? "delete" : "type"
                        csv += "\(round),\(name),\(op),\(index + 1),\((sync-start)*1e6),\((ready-start)*1e6),\(read*1e6),\(count),\(core),\(updates),\(changes),\(last),\(overrun * 1e6),\(firstChanges)\n"
                    }
                    peak = max(peak, VimeLanguageModel.footprintMB())
                    guard session.isComposing != deleting else { throw Failure.composition }
                }
            }
        }
        print("warm cpu_s=\(Double(clock() - cpuStart) / Double(CLOCKS_PER_SEC)) wall_s=\(now() - wallStart) max_sampled_mib=\(peak)")
        reportModel()
        if withModel {
            let storage = JapaneseCandidateWorker.LanguageModelStorage.shared
            guard japanese ? storage.japaneseModelVersion != nil : storage.chineseModelVersion != nil
            else { throw Failure.model }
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
    private enum Failure: Error { case timeout, config, commit, composition, model }
}
