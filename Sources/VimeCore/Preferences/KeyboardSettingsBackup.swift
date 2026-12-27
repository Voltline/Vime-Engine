import Foundation

/// One file with the keyboard settings, both user dictionaries and, when
/// asked, what input learned, for moving to a new device through Files.
/// Skins, fonts and the clipboard stay out. Restoring sets the settings it
/// holds, puts the ones that were at their default back to it, and merges
/// the dictionaries and learning with what is already there.
public nonisolated enum KeyboardSettingsBackup {
    static let version = 1
    public static let fileExtension = "vimebackup"
    /// Learned Chinese words can run to several megabytes.
    public static let maximumBytes = 32 << 20

    enum Failure: LocalizedError {
        case unreadable, newerVersion, tooLarge, pendingJapaneseDeletion, incomplete(Error)
        var errorDescription: String? {
            switch self {
            case .pendingJapaneseDeletion:
                String(localized: "日语学习记录仍在等待删除。请先打开日语键盘输入一次，再重新恢复备份。")
            case .unreadable: String(localized: "无法读取这个文件。请选择 Vime 导出的设置备份。")
            case .tooLarge: String(localized: "备份超过 32 MB，无法导出。请分开导出词库和设置。")
            case .incomplete(let error): String(localized: "恢复未完成，部分记录可能已经合并。请保留备份，稍后重试。") + " " + error.localizedDescription
            case .newerVersion: String(localized: "这个备份来自更新版本的 Vime，请先更新 App。")
            }
        }
    }

    struct Archive: Codable {
        var format = "vime-settings-backup"
        var version: Int
        var created: Date
        /// A property list of the settings.
        var settings: Data
        /// Settings still at their default when the backup was made: they are
        /// not stored, so restoring puts them back to the default. Absent in
        /// backups from before it, which leave such settings as they are.
        var defaultSettings: [String]?
        var japaneseDictionary: Data?
        var chineseDictionary: Data?
        /// Learning, each in its store's own format. Absent in older backups
        /// and when the user left learning out; older apps ignore them.
        var chineseLearnedWords: Data? = nil
        var candidatePreferences: Data? = nil
        var koreanLearning: Data? = nil
    }

    /// What a backup takes learning from and restores it to. azooKey's own
    /// conversion memory stays out: only the keyboard may write it, and it
    /// learns again as the user types; Vime's preferences, which keep each
    /// chosen conversion, come along.
    public struct Learning {
        public var chinese: ChineseLearnedWords
        /// Japanese conversions and candidate choices.
        public var preferences: CandidatePreferenceMemory?
        public var korean: KoreanPersonalLearningStore

        public init(chinese: ChineseLearnedWords, preferences: CandidatePreferenceMemory?, korean: KoreanPersonalLearningStore) {
            self.chinese = chinese
            self.preferences = preferences
            self.korean = korean
        }

        /// The keyboard's, in the App Group.
        public static func shared() -> Learning {
            Learning(chinese: .shared(), preferences: CandidatePreferenceMemory.sharedDirectory.map(CandidatePreferenceMemory.init),
                     korean: .shared)
        }
    }

    public struct Summary: Equatable {
        public var settings: Int
        public var japaneseWords: Int
        public var chineseWords: Int
        /// Learned words and preferences that were not on this device.
        public var learnedRecords = 0
        public init(settings: Int, japaneseWords: Int, chineseWords: Int, learnedRecords: Int = 0) {
            self.settings = settings
            self.japaneseWords = japaneseWords
            self.chineseWords = chineseWords
            self.learnedRecords = learnedRecords
        }
    }

    public static func make(defaults: UserDefaults, japanese: JapaneseUserDictionaryStore, chinese: ChineseUserDictionaryStore,
                     learning: Learning? = nil, now: Date = Date()) throws -> Data {
        var settings: [String: Any] = [:]
        var unchanged: [String] = []
        for key in KeyboardPreferences.backupKeys {
            if let value = defaults.object(forKey: key) { settings[key] = value } else { unchanged.append(key) }
        }
        var archive = Archive(version: version, created: now,
                              settings: try PropertyListSerialization.data(fromPropertyList: settings, format: .binary, options: 0),
                              defaultSettings: unchanged,
                              japaneseDictionary: try japanese.entries().isEmpty ? nil : japanese.exportData(),
                              chineseDictionary: try chinese.entries().isEmpty ? nil : chinese.exportData())
        if let learning {
            archive.chineseLearnedWords = try learning.chinese.backupData()
            if !KeyboardLearningResetRequests(defaults: defaults).japaneseResetPending {
                archive.candidatePreferences = try learning.preferences?.checkedBackupData()
            }
            archive.koreanLearning = try learning.korean.checkedBackupData()
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(archive)
        guard data.count <= maximumBytes else { throw Failure.tooLarge }
        return data
    }

    /// Checks the whole file before changing anything.
    public static func restore(_ data: Data, defaults: UserDefaults, japanese: JapaneseUserDictionaryStore,
                        chinese: ChineseUserDictionaryStore, learning: Learning? = nil) throws -> Summary {
        guard data.count <= maximumBytes else { throw Failure.unreadable }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let archive = try? decoder.decode(Archive.self, from: data), archive.format == "vime-settings-backup"
        else { throw Failure.unreadable }
        guard archive.version <= version else { throw Failure.newerVersion }
        guard let settings = try? PropertyListSerialization.propertyList(from: archive.settings, format: nil) as? [String: Any]
        else { throw Failure.unreadable }
        let allowed = Set(KeyboardPreferences.backupKeys)
        var values = settings.filter { allowed.contains($0.key) }
        // Skins stay out of a backup: a custom theme would show whatever skin
        // this device chose last, or none at all, so the theme here stays.
        if values["vime.theme"] as? String == "custom" { values["vime.theme"] = nil }
        // Settings the backup had at their default go back to it, so the
        // phone ends up as it was when the backup was made; only the ones
        // changed since count as restored.
        let resets = Set(archive.defaultSettings ?? []).intersection(allowed).subtracting(settings.keys)
            .filter { defaults.object(forKey: $0) != nil }
        var summary = Summary(settings: values.count + resets.count, japaneseWords: 0, chineseWords: 0)
        // Both dictionaries are checked before either is written, so a bad
        // Chinese section cannot leave the Japanese words half restored.
        let japaneseWords = try archive.japaneseDictionary.map { try japanese.prepareImport($0) }
        let chineseWords = try archive.chineseDictionary.map { try chinese.prepareImport($0) }
        let requests = KeyboardLearningResetRequests(defaults: defaults)
        var restoresPreferences = archive.candidatePreferences != nil
        // Learning is checked too, so a damaged part stops the restore here.
        if let learning {
            if let data = archive.chineseLearnedWords, !ChineseLearnedWords.isReadableBackup(data) { throw Failure.unreadable }
            if let data = archive.candidatePreferences {
                guard let preferences = learning.preferences else { throw CocoaError(.fileWriteNoPermission) }
                guard let count = preferences.backupEntryCount(data) else { throw Failure.unreadable }
                // The next Japanese conversion would discard these preferences,
                // and someone who never types Japanese never runs it. Leave the
                // deletions intact and restore everything else.
                if count > 0 && (requests.japaneseResetPending ||
                    preferences.backupConflictsWithForgets(data, queued: requests.japaneseForgets)) {
                    restoresPreferences = false
                }
            }
            if let data = archive.koreanLearning, KoreanPersonalLearningStore.backupWordCount(data) == nil { throw Failure.unreadable }
        }
        // These stores span multiple processes. Keep settings untouched until
        // all fallible merges finish, and report partial writes for safe retry.
        do {
            if let learning {
                if let data = archive.chineseLearnedWords {
                    summary.learnedRecords += try learning.chinese.restoreBackup(data)
                }
                if restoresPreferences, let data = archive.candidatePreferences, let preferences = learning.preferences {
                    summary.learnedRecords += preferences.restoreBackup(data)
                    if preferences.persistenceError != nil { throw CocoaError(.fileWriteUnknown) }
                }
                if let data = archive.koreanLearning {
                    summary.learnedRecords += try learning.korean.restoreChecked(data, destinationResetID: requests.chineseAndGlobalID)
                }
            }
            if let japaneseWords { try japanese.save(japaneseWords.merged); summary.japaneseWords = japaneseWords.added }
            if let chineseWords { try chinese.save(chineseWords.merged); summary.chineseWords = chineseWords.added }
        } catch {
            throw Failure.incomplete(error)
        }
        for (key, value) in values { defaults.set(value, forKey: key) }
        for key in resets { defaults.removeObject(forKey: key) }
        return summary
    }

    public static func suggestedFileName(on date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return "Vime-" + formatter.string(from: date)
    }
}
