#if os(Android)
import Foundation

/// The app's settings, sent by the keyboard each time it opens. They are
/// stored under the same `vime.*` keys the iOS app writes, then applied to
/// the sessions as the iOS keyboard's `reloadPreferences` does.
extension EngineHost {
    /// The settings the Android app offers; anything else is ignored.
    static let boolPreferences: Set<String> = [
        "vime.phraseSuggestions", "vime.chineseLanguageModel", "vime.undoConversionOnBackspace",
        "vime.pinyinLookupInJapanese", "vime.fullWidthSpace",
        "vime.japaneseFullWidthSymbols", "vime.liveConversion", "vime.fuzzyRetroflex", "vime.fuzzyNasal",
        "vime.fuzzyInitials", "vime.correctionSpellingHints", "vime.chineseRadicalLookup",
        "vime.chinesePunctuation", "vime.traditionalChinese", "vime.traditionalChineseTraditionalLayouts", "vime.taiwanTraditional",
        "vime.japaneseNumberForms", "vime.katakanaEnglish", "vime.koreanEnglish",
        KeyboardPreferences.personalizationSpellingKey, KeyboardPreferences.personalizationCorrectionsKey,
        KeyboardPreferences.personalizationSemanticKey,
    ]
    static let stringPreferences: Set<String> = [
        "vime.candidateRanking", "vime.japanesePunctuation", "vime.shuangpinScheme",
        "vime.chineseDateFormat", "vime.chineseTimeFormat",
    ]

    /// Whether the on-device language models are installed; until then
    /// candidates keep the dictionary's order whatever the setting says.
    nonisolated(unsafe) static var languageModels = false

    /// `{"bool": {key: Bool}, "string": {key: String}}`.
    public func setPreferences(_ json: String) -> String {
        guard let data = json.data(using: .utf8),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return state([]) }
        if let id = object["zoneID"] as? String, let offset = object["offsetSeconds"] as? NSNumber {
            AndroidConversionZone.shared.update(id: id, offset: offset.intValue)
        }
        Self.region = (object["region"] as? String)?.uppercased()
        syncExclusionPolicy()
        let defaults = KeyboardPreferences().store
        let retry = (object["retry"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        if let retry { defaults.set(retry, forKey: "vime.neuralRetryID") }
        for (key, value) in object["bool"] as? [String: Any] ?? [:] where Self.boolPreferences.contains(key) {
            if let flag = (value as? NSNumber)?.boolValue ?? (value as? Bool) { defaults.set(flag, forKey: key) }
        }
        for (key, value) in object["string"] as? [String: Any] ?? [:] where Self.stringPreferences.contains(key) {
            if let text = value as? String { defaults.set(text, forKey: key) }
        }
        for session in sessions.values { applyPreferences(to: session) }
        warmUpLanguageModel()
        return state([])
    }

    func applyPreferences(to session: any KeyboardInputSession) {
        let preferences = KeyboardPreferences()
        let models = Self.languageModels
        if let retry = preferences.neuralRetryID { session.retryLanguageModel(requestID: retry) }
        session.updateIntelligence(ranking: models ? preferences.candidateRanking : .engine,
                                   suggestionsEnabled: !privateInput && preferences.phraseSuggestions)
        session.setUndoesCommitOnBackspace(preferences.undoConversionOnBackspace)
        session.setFullWidthSpace(preferences.fullWidthSpace)
        session.setLiveConversion(preferences.liveConversion)
        session.setJapanesePunctuation(preferences.japanesePunctuation)
        session.setPinyinLookupEnabled(preferences.pinyinLookupInJapanese)
        session.setKatakanaEnglishEnabled(preferences.katakanaEnglish)
        session.setKoreanEnglishEnabled(preferences.koreanEnglish)
        session.setTraditionalChinese(preferences.traditionalChinese)
        session.setTaiwanTraditional(preferences.taiwanTraditional)
        session.setChineseLanguageModel(models && preferences.chineseLanguageModel)
        session.setFuzzyPinyin(preferences.fuzzyPinyin)
        session.setCorrectionSpellingHints(preferences.correctionSpellingHints)
        session.setRadicalLookup(preferences.chineseRadicalLookup)
        session.setChineseLayout(chineseLayout, shuangpin: preferences.shuangpinScheme)
        session.setSpecialConversionFormats(date: preferences.chineseDateFormat, time: preferences.chineseTimeFormat)
        if let chinese = session as? ChineseInputSession, let directory = Self.personalizationDirectory {
            chinese.configurePersonalization(
                spelling: preferences.personalizesSpelling, corrections: preferences.personalizesCorrections,
                semantic: preferences.personalizesSemantic, resetID: preferences.snapshot.learningResetID,
                semanticClearID: preferences.store.string(forKey: ChineseInputSession.semanticClearKey),
                defaults: preferences.store, directory: directory,
                field: { [weak self] in self.flatMap { $0.privateInput ? nil : String($0.inputField) } })
        }
    }

    nonisolated private static var personalizationDirectory: URL? {
        VimePlatform.containerURL?.appendingPathComponent(PersonalizationMetrics.folder, isDirectory: true)
    }

    /// The app's 个性化 page, on its own thread and without a keyboard running:
    /// `{"op": "stats"}` gives `{"counts": {name: Int}}`, and
    /// `{"op": "clearInterest"}` clears the interest direction alone.
    nonisolated static func personalization(_ request: String) -> String {
        let failed = #"{"error":"personalization"}"#
        guard let input = (try? JSONSerialization.jsonObject(with: Data(request.utf8))) as? [String: Any],
              let directory = personalizationDirectory else { return failed }
        switch input["op"] as? String {
        case "stats":
            guard let metrics = try? PersonalizationMetrics.read(directory: directory),
                  let counts = try? JSONEncoder().encode(metrics) else { return failed }
            return #"{"counts":"# + String(decoding: counts, as: UTF8.self) + "}"
        case "clearInterest":
            ChineseInputSession.clearSemanticProfile(in: KeyboardPreferences().store)
            return #"{"ok":true}"#
        default: return failed
        }
    }
}
#endif
