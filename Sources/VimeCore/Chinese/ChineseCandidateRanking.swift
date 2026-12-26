import Foundation

/// Reorders Rime's first complete conversions with the Chinese model.
///
/// Rime decides what the candidates are; the model only swaps places among
/// the first few, scoring each by its simplified text after the sentence
/// before the caret. Learned phrases, partial conversions and entries that
/// must not be suggested keep their places, so the model never promotes them.
///
/// For an input no dictionary entry covers, Rime makes several sentences,
/// first in its list. The model weighs all of them and the best few show;
/// without the model only Rime's first shows, as before.
nonisolated enum ChineseCandidateRanking {
    /// How many of Rime's first candidates the model may reorder.
    static let candidateLimit = 8
    /// A short run of consonants has many plausible expansions. Keep the same
    /// first-to-last cost span (roughly seven) across twice as many words.
    /// A bare retroflex initial can still become a single full syllable.
    static func isShortAbbreviation(_ input: String) -> Bool {
        (2...4).contains(input.utf8.count)
            && input != "zh" && input != "ch" && input != "sh"
            && input.utf8.allSatisfy { "bpmfdtnlgkhjqxrzcsyw".utf8.contains($0) }
    }

    /// The new list waits this long for the model, then shows Rime's order.
    static let window: TimeInterval = 0.060
    /// Scores that come after the window but within this much of the key
    /// still reorder the list it showed, once; a later key cancels them.
    static let lateWindow: TimeInterval = 0.300
    /// Rime's order is the prior: each place further down costs this much
    /// log probability, so the model needs clear evidence to move a word up.
    static let placePenalty = 1.0
    /// What a nine-key word typed by its initials pays against the model's
    /// score, in place of a place: 94 is far more often 一 than 这个, so the
    /// word needs the context's clear support to show early.
    nonisolated(unsafe) static var initialsCost = 2.0
    /// What a word spelled by one of Rime's correction rules pays, in log
    /// probability, when the keys do not all read as full syllables. Such keys
    /// are usually clean mixed typing (nme for 那么), and the model scores
    /// the shorter word a rule finds (呢) far above the word they spell.
    static let ruleSpellingCost = 8.0

    /// The candidates that pay `ruleSpellingCost` for pinyin keys `typed`.
    /// Full syllables that a rule respells pay nothing: there the keys, not
    /// an abbreviation, are the likely mistake.
    static func ruleSpellingCosts(_ candidates: [RimeCandidate], typed: String) -> [Int: Double] {
        let cost = EvalKnobs.value("zh.ruleSpellingPenalty", default: ruleSpellingCost)
        let spelled = candidates.indices.filter { candidates[$0].correction }
        guard cost != 0, !spelled.isEmpty, !PinyinSpellingCorrection.isFullSyllables(typed) else { return [:] }
        return Dictionary(uniqueKeysWithValues: spelled.map { ($0, cost) })
    }

    /// Rime's sentences the model weighs (the schema's max_sentences).
    static let sentenceLimit = 16
    /// Short of time, the model weighs half as many sentences, down to this.
    static let fewestSentences = 4
    /// Rime's sentences differ in a word or two, where its order says little,
    /// so each place further down costs only this much.
    static let sentencePlacePenalty = 0.1
    /// Sentences shown once the model has ordered them.
    static let shownSentences = 3
    /// What the last key's first sentence settled (all of it but the
    /// syllable being typed) resists change: a sentence keeping it
    /// gains up to this much, in proportion to how much of it it keeps, so
    /// the first sentence flips less between readings from key to key.
    static let keepBonus = 2.0
    /// When none of Rime's sentences keeps all the last key's first sentence
    /// settled, that settled text with the rest of the input converted after
    /// it competes too: it keeps all of it, and pays this much for not being
    /// Rime's reading.
    nonisolated(unsafe) static var stitchCost = 1.0

    /// The best value a sentence reaches in `order`: its score (with
    /// `personal`), less its place's cost, plus its share of `keepBonus`.
    static func bestSentenceValue(slots: Slots, scores: [Double], kept: [Int: Double],
                                  personal: [Int: Double]) -> Double? {
        guard scores.count == slots.count else { return nil }
        return sentenceValues(slots, scores: scores, kept: kept, personal: personal).max()
    }

    private static func sentenceValues(_ slots: Slots, scores: [Double], kept: [Int: Double],
                                       personal: [Int: Double]) -> [Double] {
        slots.sentences.enumerated().map { place, index in
            scores[place] + (personal[index] ?? 0) - sentencePlacePenalty * Double(place)
                + keepBonus * (kept[index] ?? 0)
        }
    }

    /// Whether the stitched sentence, scored `stitched`, beats the best of
    /// Rime's sentences, `best`.
    static func stitchLeads(stitched: Double, best: Double) -> Bool {
        stitched.isFinite && stitched + keepBonus - stitchCost > best
    }

    /// How much of `settled` each of Rime's sentences keeps, as its share of
    /// `keepBonus`: the characters it shares from the start, of all of them.
    static func kept(_ settled: Substring, by candidates: [RimeCandidate], run: Range<Int>) -> [Int: Double] {
        guard !settled.isEmpty else { return [:] }
        var kept: [Int: Double] = [:]
        for index in run {
            let shared = zip(candidates[index].genuine, settled).prefix { $0 == $1 }.count
            if shared > 0 { kept[index] = Double(shared) / Double(settled.count) }
        }
        return kept
    }

    /// What the model scores: Rime's sentences, then the other candidates it
    /// may reorder, all as indices into the candidates.
    struct Slots: Equatable {
        // Kept with the request so a late result uses its original cost.
        var abbreviated = false
        /// An abbreviation typed after text in the same sentence.
        var afterText = false
        /// What each place down the list costs an ordinary candidate.
        var placeCost: Double {
            guard abbreviated else { return ChineseCandidateRanking.placePenalty }
            return afterText ? EvalKnobs.value("zh.abbreviationPlaceCost", default: 0.25) : 0.5
        }
        var sentences: [Int] = []
        var others: [Int] = []
        /// Nine-key words typed by their initials among `others`: each pays
        /// `initialsCost` wherever it stands, and the rest pay their places
        /// as if it were not there.
        var initials: Set<Int> = []
        var all: [Int] { sentences + others }
        var count: Int { sentences.count + others.count }
        func scoreIndex(of index: Int) -> Int? {
            sentences.firstIndex(of: index) ?? others.firstIndex(of: index).map { sentences.count + $0 }
        }

        var canReorder: Bool { count > 1 }
    }

    /// Rime's sentences lead its list; all but the first wait for the model.
    static func sentenceRun(_ candidates: [RimeCandidate]) -> Range<Int> {
        0..<(candidates.firstIndex { !$0.sentence } ?? candidates.count)
    }

    /// The candidates the model may reorder: up to `sentenceLimit` of
    /// Rime's sentences, and the others among the first 8 shown when only
    /// Rime's first sentence counts. A short abbreviation has many readings:
    /// 16 compete, or 24 at a lower place cost `afterText`, which tells them
    /// apart. Without text the wider list put fewer wanted words first.
    /// Learned `userPhrase` entries keep their places unless the user has
    /// explicitly given negative feedback (`penalized`). Nine-key words typed
    /// by their `initials` join on top of the `candidateLimit` shown.
    static func slots(_ candidates: [RimeCandidate], sentenceLimit: Int = sentenceLimit,
                      abbreviated: Bool = false, afterText: Bool = false,
                      penalized: (String) -> Bool = { _ in false },
                      allows: (String) -> Bool) -> Slots {
        var seen = Set<String>()
        func eligible(_ index: Int) -> Bool {
            let candidate = candidates[index]
            return candidate.coversInput && (!candidate.userPhrase || penalized(candidate.text))
                && candidate.genuine.unicodeScalars.contains { $0.properties.isIdeographic }
                && allows(candidate.genuine) && allows(candidate.text)
                && seen.insert(candidate.genuine).inserted
        }
        let run = sentenceRun(candidates)
        var slots = Slots(abbreviated: abbreviated, afterText: afterText)
        let limit = !abbreviated ? candidateLimit
            : afterText ? Int(EvalKnobs.value("zh.abbreviationLimit", default: 24)) : 16
        // A first sentence the model may not move keeps the others out too.
        if !run.isEmpty, eligible(run.lowerBound) {
            slots.sentences = [run.lowerBound] + run.dropFirst().prefix(max(0, sentenceLimit - 1)).filter(eligible)
        }
        // Only the leading sentence consumes a visible slot. Initials
        // participate in scoring without consuming the ordinary word quota.
        var counted = !run.isEmpty && !candidates[run.lowerBound].initials ? 1 : 0
        for index in run.upperBound..<candidates.count {
            let initial = candidates[index].initials
            if !initial {
                guard counted < limit else { break }
                counted += 1
            }
            guard eligible(index) else { continue }
            slots.others.append(index)
            if initial { slots.initials.insert(index) }
        }
        return slots
    }

    /// How much more the sentence before the caret must favour a rival
    /// than the model does with no context, in log probability, before a
    /// learned word Rime puts first gives way: (rival − learned) after the
    /// context, less the same with no context. Offline (Tools/PreferenceStudy,
    /// Docs/Research/Personalization.md) 3 kept the learned word in 411 of 432
    /// naming contexts that wanted it, against 389 at 2, and gave way in 120
    /// of 144 that wanted its homophone, against 122.
    nonisolated(unsafe) static var learnedGuard = 3.0

    /// The learned phrase Rime puts first, which the model may move only
    /// past `learnedGuard`: nil unless the first candidate is one.
    static func learnedLead(_ candidates: [RimeCandidate]) -> Int? {
        guard let first = candidates.first, first.userPhrase, first.coversInput else { return nil }
        return 0
    }

    /// Whether the learned `lead` keeps its place against the `rival` the
    /// model put first: `scores` after the context and `blank` with none,
    /// both for `slots.all`.
    static func keepsLearned(_ lead: Int, against rival: Int, slots: Slots, scores: [Double],
                             blank: [Double]) -> Bool {
        guard let l = slots.scoreIndex(of: lead), let r = slots.scoreIndex(of: rival),
              scores.count == slots.count, blank.count == slots.count else { return true }
        return (scores[r] - scores[l]) - (blank[r] - blank[l]) <= learnedGuard
    }

    /// Each text's score with no context. It does not depend on what is
    /// typed before, so scores are kept across keys for one loaded model.
    struct BlankScores {
        static let limit = 1024
        private(set) var generation: UInt64?
        private(set) var scores: [String: Double] = [:]

        /// The scores of `texts`, asking `compute` only for those not kept.
        mutating func scores(for texts: [String], generation: UInt64?,
                             compute: ([String]) throws -> [Double]) throws -> [Double] {
            if self.generation != generation || generation == nil { self.generation = generation; scores = [:] }
            var found: [String: Double] = [:], missing: [String] = []
            for text in texts where found[text] == nil && !missing.contains(text) {
                if let known = scores[text] { found[text] = known } else { missing.append(text) }
            }
            if !missing.isEmpty {
                let values = try compute(missing)
                guard values.count == missing.count else { throw VimeLanguageModel.Failure.ineligible }
                for (text, value) in zip(missing, values) { found[text] = value }
                // A full table starts over with this key's scores.
                if scores.count + missing.count > Self.limit { scores = found }
                else { scores.merge(found) { $1 } }
            }
            return texts.compactMap { found[$0] }
        }
    }

    /// Model queue only.
    nonisolated(unsafe) private static var blankCache = BlankScores()

    private static func blankScores(_ texts: [String], model: ChineseLanguageModel, generation: UInt64?,
                                    cancelled: () -> Bool) throws -> [Double] {
        try blankCache.scores(for: texts, generation: generation) {
            try model.scores(context: "", candidates: $0, cancelled: cancelled)
        }
    }

    /// Personal ranking adjustment (positive collocation bonus minus negative feedback penalty)
    /// from `ChinesePersonalRankingCache`, omitting neutral zero slots.
    static func personal(_ candidates: [RimeCandidate], slots: Slots, before prevText: String,
                         input: String = "",
                         cache: ChinesePersonalRankingCache = .shared) -> [Int: Double] {
        var adjustments: [Int: Double] = [:]
        guard slots.count > 0 else { return adjustments }
        let adjustment = cache.scorer(prevText: prevText, input: input)
        for index in slots.all {
            let delta = adjustment(candidates[index].text)
            if delta != 0 { adjustments[index] = delta }
        }
        return adjustments
    }

    /// Rime's order, with only its first sentence.
    static func order(count: Int, sentences: Range<Int>) -> [Int] {
        Array(sentences.prefix(1)) + Array(sentences.upperBound..<max(count, sentences.upperBound))
    }

    /// Display order, as indices into the candidates: `scores` belong to
    /// `slots.all`, in order. The best `shownSentences` of Rime's sentences
    /// lead; the best of them then competes with the other slots under
    /// `placePenalty`, and the other candidates keep their places. Sentences
    /// in `kept` gain their share (0...1) of `keepBonus`; candidates in
    /// `personal` add theirs (ChinesePersonalRankingCache.adjustment, in log
    /// probability) to the model's score.
    static func order(count: Int, sentences run: Range<Int>, slots: Slots, scores: [Double],
                      kept: [Int: Double] = [:], personal: [Int: Double] = [:],
                      temporal: [Int: Double] = [:], filter: ChineseFirstPlaceFilter? = nil) -> [Int] {
        guard slots.count == scores.count, slots.canReorder, scores.allSatisfy(\.isFinite) else {
            return order(count: count, sentences: run)
        }
        // Keep score offsets aligned with the two groups passed to the model.
        let values = sentenceValues(slots, scores: scores, kept: kept, personal: personal)
        let best = values.indices.sorted { a, b in
            values[a] != values[b] ? values[a] > values[b] : a < b
        }.prefix(shownSentences)
        var order: [Int] = []
        order.reserveCapacity(count)
        if slots.sentences.count > 1 {
            for place in best { order.append(slots.sentences[place]) }
        } else {
            order.append(contentsOf: run.prefix(1))
        }
        let offset = order.count - run.upperBound
        order.append(contentsOf: run.upperBound..<max(count, run.upperBound))
        // The ordinary slots are sparse, in menu order. Do not scan the
        // rest of an expanded menu to rediscover their display positions.
        var places: [Int] = []
        var entries: [(index: Int, score: Double)] = []
        var competitors: [ChineseFirstPlaceFilter.Entry] = []
        let temporalApplies = !temporal.isEmpty && !slots.abbreviated && slots.sentences.isEmpty
        let penalty = slots.placeCost
        var plainPlace = 0
        func append(_ index: Int, at place: Int, scoreIndex: Int) {
            let initial = slots.initials.contains(index)
            let cost = initial ? initialsCost : penalty * Double(plainPlace)
            competitors.append(.init(index: index, score: scores[scoreIndex], personal: personal[index] ?? 0,
                                     place: plainPlace, initial: initial, temporal: temporal[index] ?? 0))
            if !initial { plainPlace += 1 }
            places.append(place)
            let bonus = temporal.isEmpty || initial || slots.abbreviated || !slots.sentences.isEmpty || (personal[index] ?? 0) < 0
                ? 0 : min(cost, max(0, temporal[index] ?? 0))
            entries.append((index, scores[scoreIndex] + (personal[index] ?? 0) + bonus - cost))
        }
        if let first = best.first {
            append(slots.sentences[first], at: 0, scoreIndex: first)
        }
        for (i, index) in slots.others.enumerated() {
            append(index, at: index + offset, scoreIndex: slots.sentences.count + i)
        }
        // Swift's stable sort preserves the original display order on ties.
        entries.sort { $0.score > $1.score }
        if let filter, slots.sentences.count <= 1, places.first == 0,
           let lead = filter.first(of: competitors, placeCost: penalty, initialsCost: initialsCost,
                                   temporalApplies: { temporalApplies && !$0.initial && $0.personal >= 0 },
                                   abbreviated: slots.abbreviated, afterText: slots.afterText),
           let at = entries.firstIndex(where: { $0.index == lead }), at > 0 {
            entries.insert(entries.remove(at: at), at: 0)
        }
        for (place, entry) in zip(places, entries) { order[place] = entry.index }
        return order
    }

    /// One reordering request; cancelled when Rime's candidates change.
    final class Request: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false
        // Bind priors to the model that actually scored this round, even on late publication.
        private var temporalVersion: String?
        var temporalModelVersion: String? {
            lock.lock(); defer { lock.unlock() }
            return temporalVersion
        }
        func bindTemporalModel(_ model: ChineseLanguageModel) {
            lock.lock(); defer { lock.unlock() }
            temporalVersion = model.batch.manifestDigest == ChineseTemporalPrior.manifestDigest
                ? model.version.rawValue : nil
        }
        let deadline: TimeInterval
        init(deadline: TimeInterval) { self.deadline = deadline }
        var isCancelled: Bool {
            lock.lock(); defer { lock.unlock() }
            return cancelled || ProcessInfo.processInfo.systemUptime >= deadline
        }
        func cancel() { lock.lock(); cancelled = true; lock.unlock() }
    }

    /// Scores `texts` after `context` on the model queue and reports on the
    /// main queue: nil when the model is not ready in time. A cold model
    /// loads for later requests but never holds this one. Scores of `blank`
    /// with no context follow those of `texts` (for `keepsLearned`).
    static func score(_ texts: [String], context: String, request: Request,
                      reuse: ChineseScoreHistory.Batch? = nil, blank: [String] = [],
                      completion: @escaping @MainActor ([Double]?) -> Void) {
        let storage = JapaneseCandidateWorker.LanguageModelStorage.shared
        let warm = storage.isReady(for: .chinese)
        let queuedAt = KeyboardPerformance.start()
        JapaneseCandidateWorker.modelQueue.async {
            KeyboardPerformance.record(.chineseScoringQueueWait, since: queuedAt)
            var scores: [Double]?
            let cancelled = { request.isCancelled || storage.isSuspended }
            if !cancelled(), let model = storage.chineseModel, warm, !texts.isEmpty {
                do {
                    let result: [Double]
                    if let reuse, storage.readyChineseGeneration == reuse.generation {
                        result = reuse.scores
                    } else {
                        result = try model.scores(context: context, candidates: texts, cancelled: cancelled)
                    }
                    if result.count == texts.count, !result.isEmpty, result.allSatisfy(\.isFinite) {
                        request.bindTemporalModel(model)
                        scores = result
                    }
                    if let contextual = scores, !blank.isEmpty {
                        let values = try blankScores(blank, model: model, generation: storage.readyChineseGeneration,
                                                     cancelled: cancelled)
                        scores = values.allSatisfy(\.isFinite) ? contextual + values : nil
                    }
                } catch {
                    scores = nil
                }
            }
            DispatchQueue.main.async { MainActor.assumeIsolated { completion(scores) } }
        }
    }

    /// Warms up a cold Chinese model on the model queue for later requests.
    static func warmUp() {
        let storage = JapaneseCandidateWorker.LanguageModelStorage.shared
        guard !storage.isReady(for: .chinese), !storage.isSuspended else { return }
        JapaneseCandidateWorker.modelQueue.async {
            guard !storage.isSuspended else { return }
            _ = storage.chineseModel
        }
    }

    /// Releases the Chinese model, for example when ranking is turned off.
    static func release() {
        JapaneseCandidateWorker.modelQueue.async {
            JapaneseCandidateWorker.LanguageModelStorage.shared.release(.chinese)
            ChineseSentenceGeneration.Storage.shared.release()
        }
    }

    /// Drops the cached prefix KV, transient row buffers and the generation
    /// search (up to about 10 MB of KV rows after a long sentence) while
    /// keeping the model loaded.
    static func forgetPrefix() {
        JapaneseCandidateWorker.modelQueue.async {
            JapaneseCandidateWorker.LanguageModelStorage.shared.releaseBuffers(for: .chinese)
            ChineseSentenceGeneration.Storage.shared.forgetSession()
        }
    }
}

/// Raw scores for the current composition only. Ranking and personal
/// adjustments are recomputed even when a delete retraces a typed prefix.
struct ChineseScoreHistory {
    enum Edit { case append, delete }
    struct Batch: Sendable {
        let generation: UInt64
        let scores: [Double]
    }
    private struct Entry {
        let input: String
        let context: String
        let texts: [String]
        let batch: Batch
        let bytes: Int
    }
    private var entries: [Entry] = []
    private var bytes = 0
    private static let budget = 64 * 1024

    private mutating func pop() -> Entry {
        let entry = entries.removeLast()
        bytes -= entry.bytes
        return entry
    }

    mutating func advance(to input: String) {
        while let last = entries.last, !input.utf8.starts(with: last.input.utf8) {
            _ = pop()
        }
    }

    mutating func save(input: String, context: String, texts: [String], batch: Batch) {
        guard !input.isEmpty, texts.count == batch.scores.count else { return }
        advance(to: input)
        if entries.last?.input.utf8.count == input.utf8.count { _ = pop() }
        let size = input.utf8.count + context.utf8.count + texts.reduce(0) { $0 + $1.utf8.count }
            + batch.scores.count * MemoryLayout<Double>.stride
        guard size <= Self.budget else { return }
        while entries.count >= 64 || bytes + size > Self.budget { bytes -= entries.removeFirst().bytes }
        entries.append(Entry(input: input, context: context, texts: texts, batch: batch, bytes: size))
        bytes += size
    }

    mutating func take(input: String, context: String, texts: [String], generation: UInt64?) -> Batch? {
        advance(to: input)
        guard entries.last?.input.utf8.count == input.utf8.count else { return nil }
        let entry = pop()
        // Swift String equality folds canonical equivalents. Tokenization may not.
        guard entry.batch.generation == generation, entry.context.utf8.elementsEqual(context.utf8),
              entry.texts.count == texts.count,
              zip(entry.texts, texts).allSatisfy({ $0.utf8.elementsEqual($1.utf8) }) else { return nil }
        return entry.batch
    }
}
