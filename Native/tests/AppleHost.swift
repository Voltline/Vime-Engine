import Foundation

/// Link with swift/Session.swift and the simulator's vime-host and vime archives.
@main
struct AppleHost {
    static func main() throws {
        let dictionary = URL(fileURLWithPath: CommandLine.arguments[1])
        let cache = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: cache) }
        let clock = ContinuousClock()
        let start = clock.now
        _ = try NativeSession(dictionary: dictionary, privateCache: cache)
        let ready = clock.now
        let store = cache.appendingPathComponent("native.vusr")
        let s = try NativeSession(dictionary: dictionary, privateCache: cache, personalStore: store)
        let reopened = clock.now
        check(FileManager.default.fileExists(atPath: cache.appendingPathComponent("vime-native.validation").path))
        print("Validation", start.duration(to: ready), "reopen", ready.duration(to: reopened))
        func check(_ condition: Bool) {
            if !condition { fatalError("Unexpected native session state") }
        }
        func choose(_ text: String, in frame: NativeFrame) throws -> NativeFrame {
            guard let index = frame.candidates.firstIndex(where: { $0.text == text }) else {
                fatalError("Missing \(text)")
            }
            return try s.select(index, in: frame)
        }
        _ = try s.startInput(allowLearning: true)
        let picked = try choose("你好", in: s.send("type", text: "nihao"))
        check(picked.learningRevision != nil && !FileManager.default.fileExists(atPath: store.path))
        _ = try s.acknowledge(picked, eventID: 42)
        let learned = try Data(contentsOf: store)
        _ = try s.startInput()
        let hidden = try choose("你好", in: s.send("type", text: "nihao"))
        check(hidden.learningRevision == nil)
        check(try Data(contentsOf: store) == learned)
        _ = try s.startInput(allowLearning: true)
        let again = try s.send("type", text: "nihao")
        check(try s.send("candidateActions", revision: again.revision).forget == "你好")
        _ = try s.send("forgetCandidate", revision: again.revision)
        _ = try s.startInput(allowLearning: true)
        _ = try s.send("type", text: "nihao")
        check(try s.send("candidateActions").forget == nil)
        _ = try s.startInput()
        _ = try s.send("type", text: "nihao")
        let grid = try s.send("expandedCandidates", value: 1)
        check(grid.candidates.count == 1 && grid.candidates.first?.text == "你好")
        check(try s.send("candidateActions", text: "expanded", revision: grid.revision).characters == ["你", "好"])
        let search = try s.send("emojiSearch", text: "neko")
        check(search.reading == "ねこ" && search.results?.isEmpty == false && search.revision == grid.revision)
        check(try s.send("chooseCharacter", text: "expanded:1", revision: grid.revision).edits.first?.insert == "好")
        let original = try s.send("type", text: "nihaoshijie")
        check(original.selectedRange == NSRange(location: original.preedit.utf16.count, length: 0))
        check(try s.moveCaret(toPreeditOffset: 5).preedit == original.preedit)
        check(try s.send("backspace").preedit == "nihashijie")
        let corrected = try s.send("type", text: "i")
        do {
            _ = try s.select(0, in: original)
            fatalError("Stale choice accepted")
        } catch NativeSession.Failure.stale {}
        let held = try choose("你还", in: corrected)
        check(held.edits.isEmpty && held.preedit == "你还shijie" && held.caret == 8)
        check(try s.moveCaret(toPreeditOffset: 0).caret == 2)
        let end = try s.moveCaret(toPreeditOffset: 8)
        check(try choose("世界", in: end).edits.compactMap(\.insert) == ["你还世界"])
        check(try s.send("insertLiteral", text: "𠮷👩‍💻\"\\\n").edits.first?.insert == "𠮷👩‍💻\"\\\n")
        _ = try s.send("setMode", value: 0, extra: 2)
        _ = try s.send("type", text: "nihcuiji")
        check(try s.moveCaret(toPreeditOffset: 5).caret == 6)
        _ = try s.send("backspace")
        _ = try s.send("backspace")
        check(try s.send("type", text: "hd").preedit == "ni hai shi ji")
        _ = try s.send("startInput")
        _ = try s.send("setMode", value: 1)
        check(try s.send("kana", value: 1).preedit == "か")
        check(try s.send("kanaModifier").preedit == "が")
        _ = try s.send("clearComposition")
        _ = try s.send("type", text: "kyou")
        check(try s.send("adjustRange", value: -1).range == "きょ｜う")
        check(try s.send("adjustRange", value: -1).range == "きょ｜う")
        check(try s.send("adjustRange").range == "きょう｜")
        _ = try s.send("clearComposition")
        _ = try s.startInput(allowLearning: true)
        check(try s.send("selectionReading", text: "日本語").reading == "にほんご")
        check(try s.send("selectionReading", value: 1, text: "日本語").preedit == "にほんご")
        check(try s.send("restoreSelection", text: "日本語").edits.first?.insert == "日本語")
        _ = try s.startInput()
        _ = try s.send("type", text: "nihongo")
        _ = try s.send("space")
        check(try s.send("enter").edits.first?.insert == "日本語")
        _ = try s.send("setMode", value: 2)
        check(try s.send("type", text: "ㅎㅏㄴㄱㅡㄹ").preedit == "한글")
        check(try s.send("backspace").preedit == "한그")
        check(try s.send("confirm").edits.first?.insert == "한그")
        check(try s.send("cheonjiin", text: "ㄱ").preedit == "ㄱ")
        check(try s.send("cheonjiin", text: "ㄱ").preedit == "ㅋ")
        _ = try s.send("cheonjiinNext")
        check(try s.send("cheonjiin", text: "ㄱ").preedit == "ㅋㄱ")
        _ = try s.send("cheonjiinPunctuation")
        let cycle = try s.send("cheonjiinPunctuation").edits
        check(cycle.count == 2 && cycle.first?.delete == 1 && cycle.last?.insert == ",")
        check(try s.send("englishWord", text: "Dont").contraction == "Don't")
        check(try s.send("englishWord", text: "were").contraction == nil)
        check(try s.send("englishWord", text: "Hel").completions?.isEmpty == false)
        _ = try s.send("toggleEnglish")
        let word = try s.send("type", text: "hel")
        check(word.edits.first?.insert == "hel")
        check(try s.send("setLeftContext", text: "other").candidates.isEmpty)
        _ = try s.send("handleMemoryPressure")
        check(try s.send("startInput").preedit.isEmpty)
        print("AppleHost OK")
    }
}
