import XCTest
@testable import VimeCore

/// A settings backup carries Chinese learned words, candidate preferences
/// and Korean learning, and restoring merges them into what is there.
final class KeyboardSettingsBackupLearningTests: XCTestCase {
    var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("BackupLearning-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    var suites: [String] = []

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
        for suite in suites { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
    }

    struct Device {
        let defaults: UserDefaults
        let japanese: JapaneseUserDictionaryStore
        let chinese: ChineseUserDictionaryStore
        let learning: KeyboardSettingsBackup.Learning
        let preferenceDirectory: URL
    }

    func device(_ name: String) -> Device {
        let directory = root.appendingPathComponent(name, isDirectory: true)
        let suite = "BackupLearning-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        suites.append(suite)
        let preferences = directory.appendingPathComponent("AzooKeyMemory", isDirectory: true)
        let learning = KeyboardSettingsBackup.Learning(
            chinese: ChineseLearnedWords(userDirectory: directory.appendingPathComponent("Rime"),
                                         pendingDirectory: directory.appendingPathComponent("RimePending"), defaults: defaults),
            preferences: CandidatePreferenceMemory(directory: preferences),
            korean: KoreanPersonalLearningStore(directory: directory))
        return Device(defaults: defaults, japanese: JapaneseUserDictionaryStore(directory: directory, defaults: defaults),
                      chinese: ChineseUserDictionaryStore(directory: directory, defaults: defaults), learning: learning,
                      preferenceDirectory: preferences)
    }

    func make(_ d: Device, learning: Bool = true) throws -> Data {
        try KeyboardSettingsBackup.make(defaults: d.defaults, japanese: d.japanese, chinese: d.chinese,
                                        learning: learning ? d.learning : nil)
    }

    func restore(_ data: Data, to d: Device) throws -> KeyboardSettingsBackup.Summary {
        try KeyboardSettingsBackup.restore(data, defaults: d.defaults, japanese: d.japanese, chinese: d.chinese, learning: d.learning)
    }

    func learn(_ d: Device) throws {
        try d.learning.chinese.restoreBackup(Data("你好\tni hao\t3\n".utf8))
        let preferences = try XCTUnwrap(d.learning.preferences)
        preferences.record(reading: "フンイキ", surface: "雰囲気")
        preferences.record(reading: "フンイキ", surface: "雰囲気")
        preferences.flush()
        d.learning.korean.record(word: "안녕", exclusionsActive: false)
        d.learning.korean.record(word: "안녕", exclusionsActive: false)
        // The backup reads the loaded store; releasing it would write the file
        // asynchronously and race the read.
    }

    func testLearningTravelsWithTheBackup() throws {
        let old = device("old"), new = device("new")
        try learn(old)
        let data = try make(old)
        let summary = try restore(data, to: new)
        XCTAssertEqual(summary.learnedRecords, 3)
        XCTAssertEqual(try new.learning.chinese.words().map(\.text), ["你好"])
        XCTAssertEqual(try new.learning.chinese.words().first?.commits, 3)
        // Another instance, as the keyboard would open it, reads the merge.
        let conversions = CandidatePreferenceMemory(directory: new.preferenceDirectory).learnedConversions
        XCTAssertEqual(conversions.map(\.surface), ["雰囲気"])
        XCTAssertEqual(conversions.first?.count, 2)
        let korean = KoreanPersonalLearningStore(directory: root.appendingPathComponent("new", isDirectory: true)).allWords()
        XCTAssertEqual(korean.map(\.surface), ["안녕"])
        XCTAssertEqual(korean.first?.count, 2)
    }

    func testRestoringTwiceChangesNothing() throws {
        let old = device("old"), new = device("new")
        try learn(old)
        let data = try make(old)
        _ = try restore(data, to: new)
        XCTAssertEqual(try restore(data, to: new).learnedRecords, 0, "words still waiting for the keyboard are here already")
        XCTAssertEqual(CandidatePreferenceMemory(directory: new.preferenceDirectory).learnedConversions.first?.count, 2)
        XCTAssertEqual(KoreanPersonalLearningStore(directory: root.appendingPathComponent("new", isDirectory: true)).allWords().first?.count, 2)
        XCTAssertEqual(try new.learning.chinese.words().first?.commits, 3)
    }

    func testStrongerLocalLearningStays() throws {
        let old = device("old"), new = device("new")
        try learn(old)
        let preferences = try XCTUnwrap(new.learning.preferences)
        for _ in 0..<5 { preferences.record(reading: "フンイキ", surface: "雰囲気") }
        preferences.flush()
        _ = try restore(try make(old), to: new)
        XCTAssertEqual(CandidatePreferenceMemory(directory: new.preferenceDirectory).learnedConversions.first?.count, 5)
    }

    func testLearningCanBeLeftOut() throws {
        let old = device("old"), new = device("new")
        try learn(old)
        let data = try make(old, learning: false)
        XCTAssertEqual(try restore(data, to: new).learnedRecords, 0)
        XCTAssertNil(new.learning.preferences?.backupData())
    }

    func testDamagedLearningStopsBeforeAnyChange() throws {
        let old = device("old"), new = device("new")
        try learn(old)
        old.defaults.set(true, forKey: KeyboardPreferences.backupKeys[0])
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: try make(old)) as? [String: Any])
        json["koreanLearning"] = Data("not json".utf8).base64EncodedString()
        let damaged = try JSONSerialization.data(withJSONObject: json)
        XCTAssertThrowsError(try restore(damaged, to: new))
        XCTAssertNil(new.defaults.object(forKey: KeyboardPreferences.backupKeys[0]))
        XCTAssertNil(new.learning.preferences?.backupData())
        XCTAssertEqual(try new.learning.chinese.words(), [])
    }

    func testBackupsWithoutLearningStillRestore() throws {
        let old = device("old"), new = device("new")
        old.defaults.set(true, forKey: KeyboardPreferences.backupKeys[0])
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: try make(old)) as? [String: Any])
        XCTAssertNil(json["chineseLearnedWords"])
        json["created"] = "2026-01-01T00:00:00Z"
        let summary = try restore(try JSONSerialization.data(withJSONObject: json), to: new)
        XCTAssertEqual(summary.learnedRecords, 0)
        XCTAssertEqual(summary.settings, 1)
    }
}

extension KeyboardSettingsBackupLearningTests {
    func testKoreanWriteFailureIsReportedAndRetryPersists() throws {
        let source = device("source"), target = device("target")
        XCTAssertTrue(source.learning.korean.record(word: "학교", exclusionsActive: false))
        source.learning.korean.flushSync()
        let archive = try make(source)
        let folder = root.appendingPathComponent("target")
        try Data([1]).write(to: folder)
        XCTAssertThrowsError(try restore(archive, to: target))
        XCTAssertTrue(target.learning.korean.allWords().isEmpty)
        try FileManager.default.removeItem(at: folder)
        XCTAssertEqual(try restore(archive, to: target).learnedRecords, 1)
        XCTAssertEqual(device("target").learning.korean.allWords().map(\.surface), ["학교"])
    }

    func testUnreadableLearningDestinationDoesNotChangeSettingsOrDictionaries() throws {
        let source = device("source"), target = device("target")
        source.defaults.set(1.13, forKey: "vime.heightFactor")
        try source.japanese.save([.init(reading: "おちゃ", surface: "お茶")])
        _ = try source.learning.chinese.restoreBackup(Data("茶点\tcha dian\t2\n".utf8))
        let archive = try make(source)
        let pending = target.learning.chinese.pendingDirectory
        try FileManager.default.createDirectory(at: pending.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([1]).write(to: pending)
        XCTAssertThrowsError(try restore(archive, to: target))
        XCTAssertEqual(try target.japanese.entries(), [])
        XCTAssertNil(target.defaults.object(forKey: "vime.heightFactor"))
    }

    func testMalformedUTF8RowsAreRejectedBeforeRestore() throws {
        let source = device("source"), target = device("target")
        source.defaults.set(1.13, forKey: "vime.heightFactor")
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: make(source)) as? [String: Any])
        for invalid in ["broken-row", "茶点\tcha dian\tx", "茶点\tcha dian\t1\ninvalid"] {
            json["chineseLearnedWords"] = Data(invalid.utf8).base64EncodedString()
            let archive = try JSONSerialization.data(withJSONObject: json)
            XCTAssertThrowsError(try restore(archive, to: target))
            XCTAssertNil(target.defaults.object(forKey: "vime.heightFactor"))
            XCTAssertTrue(target.learning.chinese.pendingFiles().isEmpty)
        }
    }

    func testBackupWhileResetPendingOnlyIncludesRetainedWords() throws {
        let source = device("source"), target = device("target")
        let words = source.learning.chinese
        _ = try words.restoreBackup(Data("茶点\tcha dian\t3\tvime-learned\n茶店\tcha dian\t1\n".utf8))
        XCTAssertTrue(words.applyPending())
        try words.clearLearned(requests: KeyboardLearningResetRequests(defaults: source.defaults))
        XCTAssertEqual(try restore(make(source), to: target).learnedRecords, 1)
        XCTAssertEqual(try target.learning.chinese.words().map(\.text), ["茶店"])
    }

    func testWordsTheRestoreSkipsDoNotRejectTheBackup() throws {
        let source = device("source"), target = device("target")
        source.defaults.set(1.13, forKey: "vime.heightFactor")
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: make(source)) as? [String: Any])
        let long = String(repeating: "茶", count: 70) + "\t" + Array(repeating: "cha", count: 70).joined(separator: " ")
        json["chineseLearnedWords"] = Data("# Rime user dictionary export\n\(long)\t2\n奇怪\tq1\t1\n茶点\tcha dian\t2\n".utf8)
            .base64EncodedString()
        XCTAssertEqual(try restore(JSONSerialization.data(withJSONObject: json), to: target).learnedRecords, 1)
        XCTAssertEqual(target.defaults.double(forKey: "vime.heightFactor"), 1.13)
        XCTAssertEqual(try target.learning.chinese.words().map(\.text), ["茶点"])
    }

    func testLongLearningRecordIsNotSubjectToShortcutLimit() throws {
        let source = device("source"), target = device("target")
        let reading = Array(repeating: "cha", count: 17).joined(separator: " ")
        XCTAssertNil(ChineseUserDictionaryStore.syllables(reading))
        let text = String(repeating: "茶", count: 17)
        _ = try source.learning.chinese.restoreBackup(Data("\(text)\t\(reading)\t3\tvime-learned\n".utf8))
        XCTAssertEqual(try restore(make(source), to: target).learnedRecords, 1)
        XCTAssertEqual(try target.learning.chinese.words().first?.text, text)
    }
}

extension KeyboardSettingsBackupLearningTests {
    func testUnreadablePreferencesFailLearningExportOnly() throws {
        let source = device("source")
        try FileManager.default.createDirectory(at: source.preferenceDirectory, withIntermediateDirectories: true)
        let file = source.preferenceDirectory.appendingPathComponent("VimeSelectionFrequency.json")
        let damaged = Data("incomplete".utf8)
        try damaged.write(to: file)
        XCTAssertThrowsError(try make(source))
        XCTAssertNoThrow(try make(source, learning: false))
        XCTAssertEqual(try Data(contentsOf: file), damaged)
    }

    func testUnreadableKoreanStoreFailsLearningExportOnly() throws {
        let source = device("source")
        let file = root.appendingPathComponent("source/KoreanPersonalLearning.json")
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: true)
        XCTAssertThrowsError(try make(source))
        XCTAssertNoThrow(try make(source, learning: false))
        try FileManager.default.removeItem(at: file)
        XCTAssertNoThrow(try make(source))
    }

    func testFailedPreferenceRestoreCannotResurrectForgottenEntries() throws {
        let source = device("source")
        let history = try XCTUnwrap(source.learning.preferences)
        history.record(reading: "オチャ", surface: "お茶")
        let archive = try XCTUnwrap(history.backupData())
        for action in ["clear", "forget", "externalClear"] {
            let target = device(action)
            let prefs = try XCTUnwrap(target.learning.preferences)
            try FileManager.default.createDirectory(at: target.preferenceDirectory, withIntermediateDirectories: true)
            let lock = target.preferenceDirectory.appendingPathComponent("VimeSelectionFrequency.json.lock")
            try FileManager.default.createDirectory(at: lock, withIntermediateDirectories: false)
            XCTAssertEqual(prefs.restoreBackup(archive), 0)
            XCTAssertNotNil(prefs.persistenceError)
            try FileManager.default.removeItem(at: lock)
            switch action {
            case "clear": prefs.clear()
            case "forget": prefs.forget([(reading: "オチャ", surface: "お茶")])
            default:
                CandidatePreferenceMemory(directory: target.preferenceDirectory).clear()
                prefs.refreshIfChanged()
                prefs.record(reading: "パン", surface: "パン")
                prefs.flush()
            }
            XCTAssertNil(prefs.persistenceError)
            let disk = CandidatePreferenceMemory(directory: target.preferenceDirectory)
            XCTAssertEqual(disk.learnedConversionCount, action == "externalClear" ? 1 : 0, action)
        }
    }
}

extension KeyboardSettingsBackupLearningTests {
    func testLargeChineseDictionaryFitsAndRestoresEarlierPrettyPrintedBackup() throws {
        let source = device("large"), destination = device("restored")
        let body = String(repeating: "a" + String(repeating: "\u{301}", count: 4), count: 117)
        try source.chinese.save((0..<1024).map { .init(pinyin: "cha", text: body + String($0)) })
        let entries = try source.chinese.entries()
        let pretty = JSONEncoder()
        pretty.outputFormatting = [.prettyPrinted, .sortedKeys]
        let old = try pretty.encode(ChineseUserDictionaryStore.Archive(entries: entries))
        XCTAssertGreaterThan(old.count, ChineseUserDictionaryStore.maximumBytes)
        XCTAssertLessThanOrEqual(try source.chinese.exportData().count, ChineseUserDictionaryStore.maximumBytes)
        XCTAssertEqual(try destination.chinese.importFile(old).added, 1024)
        _ = try restore(make(source, learning: false), to: device("backup"))
    }

    func testLookupFallbackDoesNotAuthorizeAnExportAfterReadFailure() throws {
        let d = device("stale")
        try d.chinese.save([.init(pinyin: "cha", text: "茶")])
        try d.japanese.save([.init(reading: "ちゃ", surface: "茶")])
        let directory = root.appendingPathComponent("stale")
        let cn = directory.appendingPathComponent("ChineseUserDictionary.json")
        let jp = directory.appendingPathComponent("UserDictionary.json")
        let goodCN = try Data(contentsOf: cn), goodJP = try Data(contentsOf: jp)
        try Data().write(to: cn)
        try Data().write(to: jp)
        d.defaults.set("external", forKey: ChineseUserDictionaryStore.revisionKey)
        d.defaults.set("external", forKey: JapaneseUserDictionaryStore.revisionKey)
        for _ in 0..<2 {
            XCTAssertEqual(d.chinese.phrases(spelledBy: "cha").count, 1)
            XCTAssertEqual(d.japanese.nativeEntries().words.count, 1)
        }
        XCTAssertThrowsError(try d.chinese.exportData())
        XCTAssertThrowsError(try d.japanese.exportData())
        try goodCN.write(to: cn)
        try goodJP.write(to: jp)
        XCTAssertEqual(try d.chinese.entries().count, 1)
        XCTAssertEqual(try d.japanese.entries().count, 1)
    }

    func testNormalizedSizeCheckedBeforeReplacingEitherDictionary() throws {
        let d = device("normalize")
        let large = String(repeating: "a" + String(repeating: "\u{0344}", count: 6), count: 100)
        XCTAssertLessThan(large.utf8.count, 2048)
        XCTAssertGreaterThan(large.precomposedStringWithCanonicalMapping.utf8.count, 2048)
        XCTAssertThrowsError(try d.chinese.save([.init(pinyin: "cha", text: large)]))
        XCTAssertThrowsError(try d.japanese.save([.init(reading: "ちゃ", surface: large)]))
    }

    func testLongPinyinIsSkippedWithoutLosingOtherRows() throws {
        let d = device("import")
        let result = try d.learning.chinese.importFile(Data(("茶\tcha\n果\t" + String(repeating: "a", count: 512) + "\n").utf8))
        XCTAssertEqual(result.added, 1)
        XCTAssertEqual(result.skipped, 1)
        XCTAssertEqual(ChineseUserDictionaryStore.syllables(String(repeating: "zhuang", count: 16))?.count, 16)
    }
}

extension KeyboardSettingsBackupLearningTests {
    func testChineseOnlyResetCannotDeleteKoreanLearning() throws {
        let d = device("languages")
        let prefs = KeyboardPreferences(defaults: d.defaults)
        let keyboard = d.learning.korean
        keyboard.applyResetIfNeeded(resetID: prefs.snapshot.learningResetID)
        _ = keyboard.record(word: "학교", exclusionsActive: false)
        keyboard.flushSync()
        prefs.learningResetRequests.chinese.request()
        keyboard.applyResetIfNeeded(resetID: prefs.snapshot.learningResetID)
        XCTAssertEqual(keyboard.frequency(of: "학교"), 1)
        prefs.learningResetRequests.request()
        keyboard.applyResetIfNeeded(resetID: prefs.snapshot.learningResetID)
        XCTAssertEqual(keyboard.frequency(of: "학교"), 0)
        keyboard.flushSync()
    }

    func testKoreanBackupSurvivesFirstKeyboardLoadWithAndWithoutPriorReset() throws {
        let d = device("origin")
        _ = d.learning.korean.record(word: "학교", exclusionsActive: false)
        d.learning.korean.flushSync()
        let data = try make(d)
        for cleared in [false, true] {
            let name = cleared ? "cleared" : "fresh"
            let dest = device(name)
            let preferences = KeyboardPreferences(defaults: dest.defaults)
            if cleared { preferences.learningResetRequests.request() }
            _ = try restore(data, to: dest)
            let keyboard = KoreanPersonalLearningStore(directory: root.appendingPathComponent(name))
            keyboard.applyResetIfNeeded(resetID: preferences.snapshot.learningResetID)
            XCTAssertEqual(keyboard.frequency(of: "학교"), 1, name)
            keyboard.flushSync()
        }
    }

    func testPendingJapaneseResetDoesNotExportDeletedPreferencesAndRestoresTheRest() throws {
        let d = device("pending")
        let preferences = try XCTUnwrap(d.learning.preferences)
        preferences.record(reading: "チャ", surface: "茶")
        preferences.flush()
        let data = try make(d)
        let requests = KeyboardLearningResetRequests(defaults: d.defaults)
        requests.japanese.request()
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let archive = try decoder.decode(KeyboardSettingsBackup.Archive.self, from: make(d))
        XCTAssertNil(archive.candidatePreferences)
        // Someone who never types Japanese never runs the clear; the rest of
        // the backup still comes back.
        XCTAssertNoThrow(try restore(data, to: d))
        requests.japanese.complete(try XCTUnwrap(requests.japanese.requestID))
        XCTAssertNoThrow(try restore(data, to: d))
    }
}

extension KeyboardSettingsBackupLearningTests {
    func testQueuedJapaneseForgetSkipsOnlyOverlappingPreferences() throws {
        let source = device("queued-source"), destination = device("queued-destination")
        try learn(source)
        let backup = try make(source)
        let requests = KeyboardLearningResetRequests(defaults: destination.defaults)
        requests.queueJapaneseForgets([("フンイキ", "雰囲気")])
        XCTAssertNoThrow(try restore(backup, to: destination))
        XCTAssertFalse(try destination.learning.chinese.words().isEmpty)
        requests.removeJapaneseForgets(requests.japaneseForgets)
        requests.queueJapaneseForgets([("チャ", "茶")])
        XCTAssertNoThrow(try restore(backup, to: destination))
    }
}

extension KeyboardSettingsBackupLearningTests {
    func testConcurrentFirstWritesCannotLoseShortcutEntries() throws {
        let d = device("simultaneous")
        let directory = root.appendingPathComponent("simultaneous")
        let cn = ChineseUserDictionaryStore(directory: directory, defaults: d.defaults)
        let jp = JapaneseUserDictionaryStore(directory: directory, defaults: d.defaults)
        let oldCN = try cn.entries(), oldJP = try jp.entries()
        try d.chinese.save([.init(pinyin: "cha", text: "茶")])
        try d.japanese.save([.init(reading: "ちゃ", surface: "茶")])
        XCTAssertThrowsError(try cn.save(oldCN + [.init(pinyin: "shui", text: "水")]))
        XCTAssertThrowsError(try jp.save(oldJP + [.init(reading: "みず", surface: "水")]))
        XCTAssertEqual(try cn.entries().map(\.text), ["茶"])
        XCTAssertEqual(try jp.entries().map(\.surface), ["茶"])
    }

    func testImportPreparedBeforeAnotherSaveCannotOverwriteItEvenWithoutDefaultsNotification() throws {
        let d = device("prepared")
        let directory = root.appendingPathComponent("prepared")
        let independent = device("separate").defaults
        let cn = ChineseUserDictionaryStore(directory: directory, defaults: independent)
        let jp = JapaneseUserDictionaryStore(directory: directory, defaults: independent)
        try d.chinese.save([.init(pinyin: "cha", text: "茶")])
        try d.japanese.save([.init(reading: "ちゃ", surface: "茶")])
        let incomingCN = try cn.prepareImport(Data("水\tshui\n".utf8))
        let incomingJP = try jp.prepareImport(Data("みず\t水\n".utf8))
        try d.chinese.save([.init(pinyin: "guo", text: "果")])
        try d.japanese.save([.init(reading: "はな", surface: "花")])
        XCTAssertThrowsError(try cn.save(incomingCN.merged))
        XCTAssertThrowsError(try jp.save(incomingJP.merged))
        XCTAssertEqual(try cn.importFile(Data("水\tshui\n".utf8)).added, 1)
        XCTAssertEqual(try jp.importFile(Data("みず\t水\n".utf8)).added, 1)
        XCTAssertEqual(try cn.entries().map(\.text), ["果", "水"])
        XCTAssertEqual(try jp.entries().map(\.surface), ["花", "水"])
    }

    func testDeletionBetweenReadAndSaveCannotResurrectWords() throws {
        let d = device("deleted")
        try d.chinese.save([.init(pinyin: "cha", text: "茶")])
        let old = try d.chinese.entries()
        let url = root.appendingPathComponent("deleted/ChineseUserDictionary.json")
        try FileManager.default.removeItem(at: url)
        XCTAssertThrowsError(try d.chinese.save(old))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertTrue(try d.chinese.entries().isEmpty)
    }
}

extension KeyboardSettingsBackupLearningTests {
    func testFailedDictionaryReadCannotTurnIntoReplacementOnSave() throws {
        let d = device("unreadable")
        try d.chinese.save([.init(pinyin: "cha", text: "茶")])
        let file = root.appendingPathComponent("unreadable/ChineseUserDictionary.json")
        let original = try Data(contentsOf: file)
        let truncated = Data(original.dropLast())
        try truncated.write(to: file)
        d.defaults.set("damaged", forKey: ChineseUserDictionaryStore.revisionKey)
        XCTAssertThrowsError(try d.chinese.entries())
        XCTAssertThrowsError(try d.chinese.save([]))
        XCTAssertEqual(try Data(contentsOf: file), truncated)
        try original.write(to: file)
        XCTAssertEqual(try d.chinese.entries().count, 1)
        XCTAssertNoThrow(try d.chinese.save([]))
    }
}
