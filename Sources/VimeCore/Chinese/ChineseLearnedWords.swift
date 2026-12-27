import CRime
import Foundation

public nonisolated struct ChineseLearnedWord: Identifiable, Hashable, Sendable {
    public var text: String
    /// Syllables separated by spaces, as Rime keeps them.
    public var pinyin: String
    public var commits: Int
    /// Typed and chosen at least once. False for a word that only came from
    /// an imported dictionary: `commits` is then what the file said.
    public internal(set) var wasLearned = false
    public var id: String { pinyin + "\t" + text }
}

/// What pinyin input learned, kept by the keyboard in Rime's user
/// dictionary. The app reads a copy of the database, since the keyboard may
/// hold it open, and leaves changes as files the keyboard merges the next
/// time it starts Rime (`RimeEngine`), so only one process ever writes it.
public nonisolated struct ChineseLearnedWords: @unchecked Sendable {
    enum Failure: LocalizedError {
        case unreadable, invalidFile, tooLarge, invalidCellDictionary, cellDictionaryTooLarge
        var errorDescription: String? {
            switch self {
            case .invalidCellDictionary: String(localized: "无法读取这个文件。请选择 .scel 格式的细胞词库。")
            case .cellDictionaryTooLarge: String(localized: "细胞词库不能超过 32 MB。")
            case .unreadable: String(localized: "暂时无法读取学到的词，请稍后再试。")
            case .invalidFile: String(localized: "无法读取文件。支持 Rime 用户词典导出的文本：每行“词语 + Tab + 拼音 + Tab + 次数”。")
            case .tooLarge: String(localized: "导入文件不能超过 4 MB。")
            }
        }
    }

    static let dictionary = "vime_pinyin"
    public static let maximumImportBytes = 4 * 1024 * 1024
    public static let maximumCellDictionaryBytes = 32 * 1024 * 1024
    /// The keyboard merges an import when it next starts Rime, so one file
    /// adds this many words at most.
    static let maximumCellDictionaryWords = 50_000
    static let revisionKey = "vime.chineseLearnedWordsRevision"
    /// The keyboard's dictionary folder, which `ChineseInputSession.userDirectory` gives inside the extension.
    let userDirectory: URL
    /// Changes waiting for the keyboard, merged in name order.
    let pendingDirectory: URL
    let defaults: UserDefaults

    init(userDirectory: URL, pendingDirectory: URL, defaults: UserDefaults) {
        self.userDirectory = userDirectory
        self.pendingDirectory = pendingDirectory
        self.defaults = defaults
    }

    /// The keyboard's, in the App Group.
    public static func shared() -> ChineseLearnedWords {
        let group = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: KeyboardPreferences.appGroup)
        let root = (group ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0])
            .appendingPathComponent("Vime", isDirectory: true)
        return ChineseLearnedWords(userDirectory: root.appendingPathComponent("Rime", isDirectory: true),
                                   pendingDirectory: root.appendingPathComponent("RimePending", isDirectory: true),
                                   defaults: group == nil ? .standard : UserDefaults(suiteName: KeyboardPreferences.appGroup) ?? .standard)
    }

    private var database: URL { userDirectory.appendingPathComponent(Self.dictionary + ".userdb", isDirectory: true) }
    var revision: String? { defaults.string(forKey: Self.revisionKey) }

    // MARK: App

    /// Learned words, most used first, with the changes still waiting applied.
    /// While a reset waits for the keyboard (`resetPending`), the database no
    /// longer counts and only what was left after the reset does.
    public func words(resetPending: Bool = false) throws -> [ChineseLearnedWord] {
        try words(resetPending: resetPending, betweenReads: {})
    }

    /// The keyboard may merge a waiting file and delete it at any moment, so
    /// the files are read before the database is copied: a change merged in
    /// between is in both, and applying it twice gives the same words.
    /// Tests merge in `betweenReads`, after the first read and before the second.
    func words(resetPending: Bool = false, betweenReads: () throws -> Void) throws -> [ChineseLearnedWord] {
        try releaseHeldFiles()
        let waiting = try checkedPendingFiles().compactMap { file -> String? in
            do { return try String(contentsOf: file, encoding: .utf8) }
            // The keyboard may just have merged this batch into the database.
            catch CocoaError.fileReadNoSuchFile { return nil }
        }
        try betweenReads()
        var words: [String: ChineseLearnedWord] = [:]
        let files = FileManager.default
        if !resetPending, files.fileExists(atPath: database.path) {
            let copy = files.temporaryDirectory.appendingPathComponent("VimeLearned-" + UUID().uuidString, isDirectory: true)
            defer { try? files.removeItem(at: copy) }
            for word in Self.parse(try exported(through: copy)) { words[word.id] = word }
        }
        for text in waiting {
            for word in Self.parse(text, allowingDeletions: true) {
                if word.commits < 0 { words[word.id] = nil }
                else { words[word.id] = ChineseLearnedWord(text: word.text, pinyin: word.pinyin,
                                                          commits: max(word.commits, words[word.id]?.commits ?? 0),
                                                          wasLearned: word.wasLearned || words[word.id]?.wasLearned == true) }
            }
        }
        return words.values.filter { $0.commits > 0 }
            .sorted { $0.commits != $1.commits ? $0.commits > $1.commits : $0.pinyin < $1.pinyin }
    }

    /// The database as text, read from a copy in `folder`. The keyboard may
    /// rewrite its files while they are copied, so a copy that fails or does
    /// not open is made again after a moment.
    private func exported(through folder: URL, attempts: Int = 4) throws -> String {
        let files = FileManager.default
        for attempt in 1...attempts {
            if attempt > 1 { Thread.sleep(forTimeInterval: 0.1 * Double(attempt - 1)) }
            let copy = folder.appendingPathComponent(String(attempt), isDirectory: true)
            let target = copy.appendingPathComponent(Self.dictionary + ".userdb", isDirectory: true)
            let text = copy.appendingPathComponent("export.txt")
            do {
                try files.createDirectory(at: copy, withIntermediateDirectories: true)
                try files.copyItem(at: database, to: target)
                // A lock file copied from the open database would keep the copy closed.
                try? files.removeItem(at: target.appendingPathComponent("LOCK"))
                if vime_rime_userdb_backup(target.path, Self.dictionary, text.path) >= 0 {
                    return try String(contentsOf: text, encoding: .utf8)
                }
            } catch where attempt < attempts {}
        }
        throw Failure.unreadable
    }

    public func delete(_ words: [ChineseLearnedWord]) throws {
        guard !words.isEmpty else { return }
        try leave(words.map { $0.text + "\t" + $0.pinyin + "\t-1\n" }.joined())
    }

    /// Whether the keyboard has yet to delete this database for a reset of
    /// Chinese or of every language. `KeyboardLearningResetRequests.isPending`
    /// does not say: a reset of every language stays pending there until
    /// Japanese runs, which it never does for someone who only types Chinese.
    public func isResetPending(_ requests: KeyboardLearningResetRequests) -> Bool {
        [requests, requests.chinese].contains { $0.pendingID(for: Self.resetStore(userDirectory)) != nil }
    }

    /// The name `RimeEngine` reports a finished reset of this folder under.
    static func resetStore(_ userDirectory: URL) -> String { "rime." + userDirectory.lastPathComponent }

    // MARK: Clearing one kind

    /// Forgets what pinyin input learned and keeps the imported words that were
    /// never chosen. The keyboard deletes the whole database for a reset, so
    /// the imported words are left for it to merge afterwards. They are written
    /// under a name it does not read before the reset is requested, and
    /// renamed after: merged any earlier, the reset would delete them too.
    public func clearLearned(requests: KeyboardLearningResetRequests) throws {
        try releaseHeldFiles()
        let before = revision
        let imported = try words(resetPending: isResetPending(requests)).filter { !$0.wasLearned }
        Self.heldLock.lock(); defer { Self.heldLock.unlock() }
        // A concurrent import or deletion changes which words must survive.
        guard before == revision else { throw Failure.unreadable }
        if !imported.isEmpty {
            try write(imported.map { "\($0.text)\t\($0.pinyin)\t\($0.commits)\n" }.joined(), as: Self.heldExtension)
        }
        try discardActiveFiles()
        requests.chinese.request()
        // The keyboard must see the request before the files.
        requests.synchronize()
        try renameHeldFiles()
    }

    /// Removes the imported words that were never chosen.
    public func clearImported(resetPending: Bool = false) throws {
        try delete(try words(resetPending: resetPending).filter { !$0.wasLearned })
    }

    private static let heldLock = NSLock()
    private static let heldExtension = "held"

    /// Files a `clearLearned` that never finished left behind.
    private func releaseHeldFiles() throws {
        Self.heldLock.lock(); defer { Self.heldLock.unlock() }
        try renameHeldFiles()
    }

    private func renameHeldFiles() throws {
        let held = try files(withExtension: Self.heldExtension)
        var changed = false
        defer { if changed { defaults.set(UUID().uuidString, forKey: Self.revisionKey) } }
        for file in held {
            try FileManager.default.moveItem(at: file, to: file.deletingPathExtension().appendingPathExtension("txt"))
            changed = true
        }
    }

    /// Rime's text export: phrase, pinyin and how often it was chosen. Lines
    /// Vime cannot use, and text it never learns, are skipped.
    public func importFile(_ data: Data) throws -> (added: Int, skipped: Int) {
        guard data.count <= Self.maximumImportBytes else { throw Failure.tooLarge }
        // Windows tools often start UTF-8 with a byte order mark, which would
        // make the first line unreadable (a header no longer reads as one).
        let data = data.starts(with: [0xEF, 0xBB, 0xBF]) ? Data(data.dropFirst(3)) : data
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16) else { throw Failure.invalidFile }
        return try importText(text)
    }

    /// A .scel cell dictionary's words, each as chosen once: they come up
    /// among the candidates, and what the user picks still ranks first.
    public func importCellDictionary(_ data: Data) throws -> (name: String, added: Int, skipped: Int) {
        guard data.count <= Self.maximumCellDictionaryBytes else { throw Failure.cellDictionaryTooLarge }
        guard let contents = try? ScelDictionary.read(data, limit: Self.maximumCellDictionaryWords), !contents.words.isEmpty
        else { throw Failure.invalidCellDictionary }
        let result = try importText(contents.words.map { $0.text + "\t" + $0.pinyin + "\t1\n" }.joined())
        return (contents.name, result.added, result.skipped)
    }

    /// Imports a dictionary of either kind, told apart by its contents: a .scel
    /// cell dictionary (`name` is its own) or Rime's text (`name` is empty).
    public func importDictionary(_ data: Data) throws -> (name: String, added: Int, skipped: Int) {
        if ScelDictionary.isCellDictionary(data) { return try importCellDictionary(data) }
        let result = try importFile(data)
        return ("", result.added, result.skipped)
    }

    // MARK: Backup

    /// Learned words in Rime's text export, for a settings backup; nil when none.
    public func backupData() throws -> Data? {
        let words = try words(resetPending: isResetPending(.init(defaults: defaults)))
        return words.isEmpty ? nil : Data(("# Rime user dictionary export\n" + words.map {
            "\($0.text)\t\($0.pinyin)\t\($0.commits)" + ($0.wasLearned ? "\tvime-learned" : "") + "\n"
        }.joined()).utf8)
    }

    /// Whether a backup's text can be read; checks without changing anything.
    /// Only the layout of each line is checked: a truncated or damaged file
    /// stops here, while words the restore would skip (too long, an unusual
    /// code) do not reject a backup this or an earlier version exported.
    public static func isReadableBackup(_ data: Data) -> Bool {
        guard let text = String(data: data, encoding: .utf8) else { return false }
        return text.split(whereSeparator: \.isNewline).allSatisfy { line in
            if line.hasPrefix("#") { return true }
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
            return (fields.count == 3 || (fields.count == 4 && fields[3] == "vime-learned"))
                && !fields[0].trimmingCharacters(in: .whitespaces).isEmpty
                && Int(fields[2].trimmingCharacters(in: .whitespaces)) != nil
        }
    }

    /// Leaves a backup's words for the keyboard, which merges them when it
    /// next starts Rime: each word keeps the higher of the two counts. The
    /// number of words that were not here, waiting ones included.
    @discardableResult
    public func restoreBackup(_ data: Data) throws -> Int {
        guard let text = String(data: data, encoding: .utf8) else { throw Failure.invalidFile }
        let known = Set(try words(resetPending: isResetPending(.init(defaults: defaults))).map(\.id))
        return try importText(text, restoring: true, known: known).added
    }

    private func importText(_ text: String, restoring: Bool = false, known: Set<String> = []) throws -> (added: Int, skipped: Int) {
        var lines = "", added = 0, skipped = 0
        let active = LearningExclusionPolicy.isActive()
        var seen = known
        for line in text.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            guard let word = Self.word(line, checkingPinyin: true, restoring: restoring), word.commits > 0, word.text.count <= 64,
                  LearningExclusionPolicy.allowsLearning(word.text, active: active)
            else { skipped += 1; continue }
            lines += word.text + "\t" + word.pinyin + "\t" + String(min(word.commits, 1000))
                + (restoring && word.wasLearned ? "\tvime-learned" : "") + "\n"
            if !restoring || seen.insert(word.id).inserted { added += 1 }
        }
        guard restoring || (added > 0 || skipped == 0) && added + skipped > 0 else { throw Failure.invalidFile }
        if !lines.isEmpty { try leave(lines) }
        return (added, skipped)
    }

    func exportText() throws -> Data { Self.exportText(try words()) }

    /// Words already read (the app's list), so exporting does not copy and
    /// read the database again on the main thread.
    public static func exportText(_ words: [ChineseLearnedWord]) -> Data {
        Data(("# Rime user dictionary export\n" + words.map { "\($0.text)\t\($0.pinyin)\t\($0.commits)\n" }.joined()).utf8)
    }

    /// Changes waiting are dropped with the dictionary they were meant for.
    public func discardPending() {
        Self.heldLock.lock(); defer { Self.heldLock.unlock() }
        // A global clear also retires imports staged by an interrupted language-only reset.
        for file in (try? files(withExtension: Self.heldExtension)) ?? [] {
            try? FileManager.default.removeItem(at: file)
        }
        try? discardActiveFiles()
    }

    private func discardActiveFiles() throws {
        defer { defaults.set(UUID().uuidString, forKey: Self.revisionKey) }
        var failure: Error?
        for file in try checkedPendingFiles() {
            do { try FileManager.default.removeItem(at: file) }
            catch CocoaError.fileNoSuchFile { continue } // Already merged by the keyboard.
            catch { failure = error }
        }
        if let failure { throw failure }
    }

    /// Lines in one waiting file. The keyboard merges a file in one go
    /// (2,000 words take about 40 ms in the simulator) and can stop between
    /// files when a key comes, so a large import never holds up typing.
    static let pendingFileLines = 2_000

    private func leave(_ lines: String) throws {
        Self.heldLock.lock(); defer { Self.heldLock.unlock() }
        try write(lines, as: "txt")
        defaults.set(UUID().uuidString, forKey: Self.revisionKey)
    }

    private func write(_ lines: String, as pathExtension: String) throws {
        try FileManager.default.createDirectory(at: pendingDirectory, withIntermediateDirectories: true)
        let name = String(format: "%.6f", Date().timeIntervalSince1970) + "-" + UUID().uuidString
        let all = lines.split(separator: "\n", omittingEmptySubsequences: true)
        for (index, start) in stride(from: 0, to: all.count, by: Self.pendingFileLines).enumerated() {
            let part = all[start..<min(start + Self.pendingFileLines, all.count)].joined(separator: "\n") + "\n"
            // The index keeps the parts in order among the sorted names.
            let file = pendingDirectory.appendingPathComponent(name + String(format: "-%05d.", index) + pathExtension)
            try Data(part.utf8).write(to: file, options: .atomic)
        }
    }

    /// Whether anything learned may be stored, without reading the database.
    public var hasStoredRecords: Bool {
        FileManager.default.fileExists(atPath: database.path) || !pendingFiles().isEmpty
            || (try? files(withExtension: Self.heldExtension).isEmpty) == false
    }

    func pendingFiles() -> [URL] {
        (try? checkedPendingFiles()) ?? []
    }

    func checkedPendingFiles() throws -> [URL] {
        try files(withExtension: "txt")
    }

    private func files(withExtension suffix: String) throws -> [URL] {
        let names: [String]
        do { names = try FileManager.default.contentsOfDirectory(atPath: pendingDirectory.path) }
        catch CocoaError.fileReadNoSuchFile, CocoaError.fileNoSuchFile { return [] }
        return names.filter { $0.hasSuffix("." + suffix) }.sorted().map { pendingDirectory.appendingPathComponent($0) }
    }

    // MARK: Keyboard

    /// Merges the waiting changes into the dictionary, in order, until
    /// `shouldStop` says a key is waiting. Rime must not be running on it.
    /// A change that fails stays for a later try. Returns whether every
    /// change was tried; the rest wait for the next start. `files` limits it to
    /// the ones listed before looking for a reset, see `RimeEngine.start`.
    @discardableResult
    func applyPending(_ files: [URL]? = nil, shouldStop: () -> Bool = { false }) -> Bool {
        try? FileManager.default.createDirectory(at: userDirectory, withIntermediateDirectories: true)
        guard let batches = files ?? (try? checkedPendingFiles()) else { return false }
        for file in batches {
            // Keep later deletions behind any failed insertion, even on retry.
            if shouldStop() { return false }
            guard vime_rime_userdb_restore(database.path, Self.dictionary, file.path) >= 0 else { return false }
            do { try FileManager.default.removeItem(at: file) }
            catch CocoaError.fileNoSuchFile { continue }
            catch { return false }
        }
        return true
    }

    // MARK: Text

    static func parse(_ text: String, allowingDeletions: Bool = false) -> [ChineseLearnedWord] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            guard !line.hasPrefix("#"), let word = word(line), allowingDeletions || word.commits > 0 else { return nil }
            return word
        }
    }

    /// Rime's own lines keep the code as it is; imported ones must spell syllables.
    private static func word(_ line: Substring, checkingPinyin: Bool = false, restoring: Bool = false) -> ChineseLearnedWord? {
        let columns = line.split(separator: "\t", omittingEmptySubsequences: false)
        guard columns.count >= 2 else { return nil }
        let text = columns[0].trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, !text.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              let syllables = checkingPinyin ? ChineseUserDictionaryStore.syllables(String(columns[1]), maximum: restoring ? 64 : 16)
                : columns[1].split(separator: " ").map(String.init),
              !syllables.isEmpty else { return nil }
        let commits = columns.count >= 3 ? Int(columns[2].trimmingCharacters(in: .whitespaces)) ?? 1 : 1
        return ChineseLearnedWord(text: text, pinyin: syllables.joined(separator: " "), commits: commits,
                                  wasLearned: columns.count == 4 && columns[3] == "vime-learned")
    }
}
