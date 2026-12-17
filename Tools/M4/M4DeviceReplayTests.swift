import XCTest
@testable import VimeCore

/// Copy into Tests/UIKit/Diagnostics in each client snapshot. No user text
/// or candidate strings are logged. Use the same device for each run.
@MainActor final class M4DeviceReplayTests: XCTestCase {
    func testReplay() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        typealias Worker = JapaneseCandidateWorker
        Worker.LanguageModelStorage.testBundle = Bundle(for: Self.self)
        defer { Worker.LanguageModelStorage.testBundle = nil }
        let traces: [(String, ChineseKeyboardLayout, String)] = [
            ("short", .fullPinyin, "nihao"),
            ("long55", .fullPinyin, "womenjintianxiawuqukafeitingtantanzhegexiangmudejinzhan"),
            ("long60", .fullPinyin, "zhegewentiwomenyijingtaolunlehenjiulekeshihaishimeiyoujieguo"),
            ("nine", .nineKey, "64426744543"), ("flypy", .shuangpin, "nihcuijp"),
            ("romaji", .fullPinyin, "kyouhaiitenkidesune"), ("kana", .fullPinyin, "きょうはいいてんきですね")
        ]
        let zh: any KeyboardInputSession
        let ja: any KeyboardInputSession
        #if M4_NATIVE
        let engine = try NativeEngine(dictionary: XCTUnwrap(NativeEngine.bundledDictionary), privateCache: root)
        zh = NativeInputSession(language: .chinese, engine: engine)
        ja = NativeInputSession(language: .japanese, engine: engine)
        #else
        zh = ChineseInputSession(engine: RimeEngine(data: try XCTUnwrap(RimeEngine.bundledData),
                                                   userDirectory: root, permitsLearning: false))
        ja = KeyboardSession(asynchronousCandidates: true, memoryDirectoryURL: root, permitsLearning: false)
        #endif
        func now() -> Double { ProcessInfo.processInfo.systemUptime }
        for enabled in [false, true] {
            for (name, layout, keys) in traces {
                let japanese = name == "romaji" || name == "kana"
                let input = japanese ? ja : zh
                input.reset(preservingContext: false)
                if !japanese { input.setChineseLayout(layout, shuangpin: .flypy) }
                input.updateIntelligence(ranking: enabled && japanese ? .languageModel : .engine, suggestionsEnabled: true)
                if !japanese { input.setChineseLanguageModel(enabled) }
                if enabled {
                    let loaded = Worker.modelQueue.sync {
                        let storage = Worker.LanguageModelStorage.shared
                        return japanese ? storage.japaneseV6Model != nil : storage.chineseModel != nil
                    }
                    XCTAssertTrue(loaded)
                }
                var stamp: Double?
                input.onCandidatesChange = {
                    if stamp == nil && input.candidatesAreCurrent { stamp = now() }
                }
                defer { input.onCandidatesChange = nil }
                func settle() throws {
                    let end = now() + 5
                    while !input.candidatesAreCurrent {
                        if now() >= end { throw Failure.timeout }
                        CFRunLoopRunInMode(.defaultMode, 0.005, true)
                    }
                }
                try settle()
                for pass in 0...1 {
                    let cpu = clock()
                    for deleting in [false, true] {
                        var times = [Double](), sync = [Double]()
                        var empty = 0
                        for key in keys {
                            if deleting && !input.isComposing { break }
                            stamp = nil
                            let start = now()
                            let edits = deleting ? input.backspace() : input.type(String(key))
                            let returned = now()
                            let immediate = input.candidatesAreCurrent
                            try settle()
                            let ready = immediate ? returned : try XCTUnwrap(stamp)
                            if input.stripPresentations.isEmpty { empty += 1 }
                            XCTAssertTrue(edits.isEmpty)
                            sync.append((returned - start) * 1000)
                            times.append((ready - start) * 1000)
                            if enabled {
                                while now() < start + 0.04 {
                                    CFRunLoopRunInMode(.defaultMode, max(0, start + 0.04 - now()), true)
                                }
                            }
                        }
                        XCTAssertEqual(input.isComposing, !deleting)
                        guard pass == 1, !times.isEmpty else { continue }
                        func stats(_ values: [Double]) -> String {
                            let sorted = values.sorted()
                            return [50, 95, 99, 100].map {
                                String(sorted[(sorted.count * $0 - 1) / 100])
                            }.joined(separator: ",")
                        }
                        print("M4DEVICE \(name) model=\(enabled) delete=\(deleting) n=\(times.count) empty=\(empty) sync_ms=\(stats(sync)) ready_ms=\(stats(times))")
                    }
                    if pass == 1 {
                        print("M4COST \(name) model=\(enabled) cpu=\(Double(clock()-cpu)/Double(CLOCKS_PER_SEC)) mib=\(VimeLanguageModel.footprintMB())")
                    }
                }
            }
        }
    }
    private enum Failure: Error { case timeout }
}
