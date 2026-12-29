import Foundation

/// Online single-branch syllable-boundary consensus sliding-[CTX] decoder
/// for `vimeml-zh-v3-20m` (and compatible `inc-kl-r2` / `rs-p05` policies),
/// aligned with `zh_v3_inc_search.py` and `verify_coreml_incremental_v3.py`.
///
/// Confined to the model queue.
nonisolated final class ChineseConsensusSlidingDecoder {
    struct Policy: Equatable, Sendable {
        var name: String
        var endMode: ChineseConstrainedGeneration.TaskEndMode
        var maxActiveSyllables: Int
        var minLookaheadSyllables: Int = 3
        var commitMargin: Double = 0.8
        var allowForcedCommit: Bool = false
        var warmBeam: Bool = true
        var warmTailSyllables: Int = 3
        var warmKeep: Int = 5
        var freeKeep: Int = 2
        var hysteresisEta: Double = 0.6
        var rescoreWeight: Double = 1.6
        var beam: Int = 16
        var topk: Int = 10
        var rescoreTopK: Int = 0
        var rescoreSkipMargin: Double = 0.0

        static func rsp05ConsS6() -> Policy {
            Policy(name: "rsp05_cons_s6", endMode: .eos, maxActiveSyllables: 6)
        }

        static func rsp05ConsS7() -> Policy {
            Policy(name: "rsp05_cons_s7", endMode: .eos, maxActiveSyllables: 7)
        }

        static func incKLR2ConsS6(contID: Int32 = ChineseConstrainedGeneration.contID) -> Policy {
            Policy(name: "inc_kl_r2_cons_s6",
                   endMode: .contOrEos(contID: contID, contBias: -0.6),
                   maxActiveSyllables: 6)
        }

        static func incKLR2ConsS7(contID: Int32 = ChineseConstrainedGeneration.contID) -> Policy {
            Policy(name: "inc_kl_r2_cons_s7",
                   endMode: .contOrEos(contID: contID, contBias: -0.6),
                   maxActiveSyllables: 7)
        }

        static func incKLR2ConsS7B12G4(contID: Int32 = ChineseConstrainedGeneration.contID) -> Policy {
            Policy(name: "inc_kl_r2_cons_s7_b12_g4",
                   endMode: .contOrEos(contID: contID, contBias: -0.6),
                   maxActiveSyllables: 7,
                   beam: 12,
                   topk: 10,
                   rescoreTopK: 4,
                   rescoreSkipMargin: 3.5)
        }

        static func incKLR2ConsS6B12G4(contID: Int32 = ChineseConstrainedGeneration.contID) -> Policy {
            Policy(name: "inc_kl_r2_cons_s6_b12_g4",
                   endMode: .contOrEos(contID: contID, contBias: -0.6),
                   maxActiveSyllables: 6,
                   beam: 12,
                   topk: 10,
                   rescoreTopK: 4,
                   rescoreSkipMargin: 3.5)
        }

        /// Frozen production policy (`s7_b12_g4`) for `vimeml-zh-v3-20m`.
        /// Validates that the tokenizer encodes `"\u{1D}"` to `CONT_ID = 37`; falls back
        /// safely to `.eos` if a different tokenizer is ever loaded.
        static func productionDefault(tokenizer: VimeSentenceTokenizer) -> Policy {
            if let contID = ChineseConsensusSlidingDecoder.resolveContID(tokenizer: tokenizer),
               contID == ChineseConstrainedGeneration.contID {
                return incKLR2ConsS7B12G4(contID: contID)
            }
            return rsp05ConsS7()
        }
    }

    struct Candidate: Equatable, Sendable {
        let fullText: String
        let tailText: String
        let tailTokens: [Int32]
        let taskScore: Double
        let modelScore: Double?
        let rawScore: Double
        let effectiveScore: Double
    }

    struct StepStats: Sendable {
        var extendPrefixSeconds = 0.0
        var searchModelSeconds = 0.0
        var searchSettleSeconds = 0.0
        var rescoreSeconds = 0.0
        var totalSeconds = 0.0
        var decodeCalls = 0
        var decodeRows = 0
        var activeSyllables = 0
        var committedChars = 0
        var didSlideCommit = false
        var didRollback = false
        var rescoreSkipped = false
    }

    struct StepOutput: Sendable {
        let top1: String
        let candidates: [Candidate]
        let committedText: String
        let committedKeyPos: Int
        let extraModelScores: [String: Double]
        let stats: StepStats
    }

    private struct Snapshot {
        let rawKeys: String
        let keyLen: Int
        let committedText: String
        let committedKeyPos: Int
        let prevTop1: String
        let prevTailPaths: [[Int32]]
        let prefixSnapshot: VimeKVBatchLanguageModel.PrefixSnapshot?
    }

    let generator: ChineseSentenceGeneration.Storage.Generator
    let scorer: ChineseLanguageModel
    let policy: Policy
    let baseContext: String
    let validSyllables: Set<[UInt8]>
    let validInitials: Set<[UInt8]>

    private(set) var committedText = ""
    private(set) var committedKeyPos = 0
    private(set) var prevTop1 = ""
    private var prevTailPaths: [[Int32]] = []
    private var history: [Snapshot] = []

    init(generator: ChineseSentenceGeneration.Storage.Generator,
         scorer: ChineseLanguageModel,
         policy: Policy,
         baseContext: String) {
        self.generator = generator
        self.scorer = scorer
        self.policy = policy
        self.baseContext = baseContext
        self.validSyllables = generator.lexicon.syllables
        var inits = Set<[UInt8]>()
        for syl in generator.lexicon.syllables where !syl.isEmpty {
            inits.insert([syl[0]])
            if syl.count >= 2 {
                let p2 = Array(syl.prefix(2))
                if p2 == [122, 104] || p2 == [99, 104] || p2 == [115, 104] {
                    inits.insert(p2)
                }
            }
        }
        self.validInitials = inits
    }

    /// Validates that the tokenizer encodes `"\u{1D}"` (`<0x1D>`) to `[37]`.
    static func resolveContID(tokenizer: VimeSentenceTokenizer) -> Int32? {
        guard let ids = try? tokenizer.encode("\u{1D}"), ids.count == 1 else { return nil }
        return ids[0]
    }

    func reset() {
        committedText = ""
        committedKeyPos = 0
        prevTop1 = ""
        prevTailPaths = []
        history = []
    }

    // MARK: - Zero-oracle syllable cutting & char-to-key alignment

    /// Pure-keys minimum-unit segmentation DP matching `alignment.py:min_syllable_cuts`.
    /// Returns monotonically increasing cumulative ASCII byte offsets `[c_1, ..., c_S]`
    /// with `c_S == keys.utf8.count` (ignoring trailing `'`).
    static func minSyllableCuts(
        keys: String,
        validSyllables: Set<[UInt8]>,
        validInitials: Set<[UInt8]>
    ) -> [Int] {
        let bytes = Array(keys.utf8)
        let n = bytes.count
        guard n > 0 else { return [] }
        var dp = [Double](repeating: .infinity, count: n + 1)
        var back = [(prev: Int, emit: Bool)?](repeating: nil, count: n + 1)
        dp[0] = 0.0
        for p in 0..<n {
            let cur = dp[p]
            guard cur.isFinite else { continue }
            if bytes[p] == 39 { // "'"
                if cur < dp[p + 1] {
                    dp[p + 1] = cur
                    back[p + 1] = (p, false)
                }
                continue
            }
            let maxE = min(n, p + 6)
            for e in (p + 1)...maxE {
                if bytes[e - 1] == 39 { break }
                let seg = Array(bytes[p..<e])
                let cost: Double?
                if validSyllables.contains(seg) {
                    cost = 1.0 - 1e-4 * Double(seg.count)
                } else if seg.count <= 2 && validInitials.contains(seg) {
                    cost = 1.35
                } else {
                    cost = nil
                }
                if let cost {
                    let val = cur + cost
                    if val < dp[e] {
                        dp[e] = val
                        back[e] = (p, true)
                    }
                }
            }
            let fallback = cur + 3.0
            if fallback < dp[p + 1] {
                dp[p + 1] = fallback
                back[p + 1] = (p, true)
            }
        }
        var cuts: [Int] = []
        var curP = n
        while curP > 0, let entry = back[curP] {
            if entry.emit { cuts.append(curP) }
            curP = entry.prev
        }
        cuts.reverse()
        return cuts
    }

    /// Exact DP returning cumulative ASCII byte end positions `[p_1, ..., p_M]` for each
    /// character in `output`, matching `alignment.py:align_chars_to_keys`.
    static func alignCharsToKeys(
        keys: String,
        output: String,
        lexicon: ChinesePinyinLexicon
    ) -> [Int]? {
        let scalars = Array(output.unicodeScalars)
        let bytes = Array(keys.utf8)
        let m = scalars.count
        let n = bytes.count
        guard m > 0, n > 0 else { return nil }
        let negInf = -1
        var dp = [[Int]](repeating: [Int](repeating: negInf, count: n + 1), count: m + 1)
        var back = [[Int?]](repeating: [Int?](repeating: nil, count: n + 1), count: m + 1)
        dp[0][0] = 0
        for i in 0..<m {
            let sps = Set(lexicon.spellings(of: scalars[i]))
            guard !sps.isEmpty else { return nil }
            for p in 0..<n {
                let cur = dp[i][p]
                if cur == negInf { continue }
                var starts = [p]
                if p > 0 && bytes[p] == 39 && p + 1 < n {
                    starts.append(p + 1)
                }
                for s in starts {
                    let maxE = min(n, s + 6)
                    for e in (s + 1)...maxE {
                        if s > p {
                            let c = bytes[s]
                            if c != 97 && c != 101 && c != 111 { continue } // a, e, o
                        }
                        let seg = Array(bytes[s..<e])
                        if sps.contains(seg) {
                            let candScore = cur + (e - s) * 10 + (seg.count > 1 ? 1 : 0)
                            if candScore > dp[i + 1][e] {
                                dp[i + 1][e] = candScore
                                back[i + 1][e] = p
                            }
                        }
                    }
                }
            }
        }
        guard dp[m][n] != negInf else { return nil }
        var ends = [Int](repeating: 0, count: m)
        var curP = n
        for i in stride(from: m, through: 1, by: -1) {
            ends[i - 1] = curP
            guard let prevP = back[i][curP] else { return nil }
            curP = prevP
        }
        guard curP == 0 else { return nil }
        return ends
    }

    /// Trims trailing apostrophes or up to 3 unreachable trailing letters,
    /// matching `inc_search.py:_trim_reachable`.
    static func trimReachable(keys: String, lexicon: ChinesePinyinLexicon) -> String {
        func rstripApostrophe(_ s: String) -> String {
            var out = s
            while out.last == "'" { out.removeLast() }
            return out
        }
        let k = rstripApostrophe(keys)
        guard !k.isEmpty else { return "" }
        if let typed = ChinesePinyinKeys(k),
           ChineseConstrainedGeneration.reachable(typed, lexicon: lexicon).first == true {
            return k
        }
        let limit = min(4, k.count)
        if limit > 1 {
            for drop in 1..<limit {
                let cand = rstripApostrophe(String(k.dropLast(drop)))
                if !cand.isEmpty, let typed = ChinesePinyinKeys(cand),
                   ChineseConstrainedGeneration.reachable(typed, lexicon: lexicon).first == true {
                    return cand
                }
            }
        }
        return ""
    }

    private func currentContext(tailKeys: String) -> String {
        let fullCtx = baseContext + committedText
        let tailTokCount = (try? generator.tokenizer.encode(tailKeys).count) ?? tailKeys.count
        let maxCtxToks = max(0, VimeLanguageModel.contextLength - tailTokCount - 36)
        guard let ctxIDs = try? generator.tokenizer.encode(fullCtx), ctxIDs.count > maxCtxToks else {
            return fullCtx
        }
        var keep = fullCtx
        while !keep.isEmpty, ((try? generator.tokenizer.encode(keep).count) ?? 0) > maxCtxToks {
            let drop = max(1, keep.count / 8)
            keep = String(keep.dropFirst(drop))
        }
        return keep
    }

    // MARK: - Step with snapshot-stack rollback

    /// Processes the current full key string (supporting forward typing and
    /// backspace rollback across commit boundaries).
    /// `extraRescoreTexts` are scored in the same single `score_b16` call (after
    /// `ctx`) so callers can weigh an external lead with zero extra model calls.
    func step(rawKeys: String, extraRescoreTexts: [String] = [], cancelled: () -> Bool = { false }) throws -> StepOutput {
        let stepStart = ProcessInfo.processInfo.systemUptime
        var stats = StepStats()

        // Snapshot rollback whenever keystrokes shrink or diverge from the last snapshot.
        let keyLen = rawKeys.utf8.count
        let shrunkOrDiverged: Bool
        if let last = history.last {
            shrunkOrDiverged = keyLen <= last.keyLen || !rawKeys.hasPrefix(last.rawKeys)
        } else {
            shrunkOrDiverged = false
        }
        if shrunkOrDiverged {
            while let last = history.last,
                  last.keyLen >= keyLen || !rawKeys.hasPrefix(last.rawKeys) {
                history.removeLast()
            }
            if let snap = history.last {
                committedText = snap.committedText
                committedKeyPos = snap.committedKeyPos
                prevTop1 = snap.prevTop1
                prevTailPaths = snap.prevTailPaths
                generator.model.batch.restorePrefixSnapshot(snap.prefixSnapshot)
            } else {
                committedText = ""
                committedKeyPos = 0
                prevTop1 = ""
                prevTailPaths = []
                generator.model.batch.forgetPrefix()
            }
            stats.didRollback = true
        }

        let rawBytes = Array(rawKeys.utf8)
        let clampedPos = min(committedKeyPos, rawBytes.count)
        let activeRaw = String(decoding: rawBytes[clampedPos...], as: UTF8.self)
        let activeKeys = Self.trimReachable(keys: activeRaw, lexicon: generator.lexicon)
        stats.committedChars = committedText.count
        guard !activeKeys.isEmpty else {
            stats.totalSeconds = ProcessInfo.processInfo.systemUptime - stepStart
            let out = StepOutput(top1: committedText, candidates: [], committedText: committedText,
                                 committedKeyPos: committedKeyPos, extraModelScores: [:], stats: stats)
            history.append(Snapshot(rawKeys: rawKeys, keyLen: keyLen, committedText: committedText,
                                    committedKeyPos: committedKeyPos, prevTop1: prevTop1,
                                    prevTailPaths: prevTailPaths,
                                    prefixSnapshot: generator.model.batch.capturePrefixSnapshot()))
            return out
        }

        let cuts = Self.minSyllableCuts(keys: activeKeys, validSyllables: validSyllables, validInitials: validInitials)
        stats.activeSyllables = cuts.count

        let ctx = currentContext(tailKeys: activeKeys)
        let plainActive = ChineseSentenceGeneration.plainKeys(activeKeys)
        guard let typed = ChinesePinyinKeys(activeKeys),
              let parts = try? ChineseConstrainedGeneration.taskPromptParts(
                  context: ctx, keys: plainActive, tokenizer: generator.tokenizer) else {
            stats.totalSeconds = ProcessInfo.processInfo.systemUptime - stepStart
            return StepOutput(top1: prevTop1.isEmpty ? committedText : prevTop1, candidates: [],
                              committedText: committedText, committedKeyPos: committedKeyPos,
                              extraModelScores: [:], stats: stats)
        }

        var warmConfig: ChineseConstrainedGeneration.WarmBeamConfig?
        if policy.warmBeam && !prevTailPaths.isEmpty {
            var prefixes = Set<[Int32]>()
            for path in prevTailPaths.prefix(6) {
                for k in 1...path.count {
                    prefixes.insert(Array(path.prefix(k)))
                }
            }
            let plainCuts = Self.minSyllableCuts(keys: plainActive, validSyllables: validSyllables, validInitials: validInitials)
            let tailPos = plainCuts.count > policy.warmTailSyllables
                ? plainCuts[plainCuts.count - policy.warmTailSyllables - 1]
                : 0
            warmConfig = ChineseConstrainedGeneration.WarmBeamConfig(
                prefixes: prefixes,
                tailPosition: tailPos,
                warmKeep: policy.warmKeep,
                freeKeep: policy.freeKeep
            )
        }

        var params = ChineseConstrainedGeneration.Parameters()
        params.beam = policy.beam
        params.count = policy.topk
        let searchOutput = try ChineseConstrainedGeneration.generateTask(
            model: generator.model,
            vocabulary: generator.vocabulary,
            lexicon: generator.lexicon,
            keys: typed,
            contextPrefix: parts.contextPrefix,
            keySuffix: parts.keySuffix,
            parameters: params,
            endMode: policy.endMode,
            warmBeam: warmConfig,
            cancelled: cancelled
        )
        stats.extendPrefixSeconds = searchOutput.stats.prefixSeconds
        stats.searchModelSeconds = searchOutput.stats.modelSeconds
        stats.searchSettleSeconds = searchOutput.stats.settleSeconds
        stats.decodeCalls = searchOutput.stats.calls
        stats.decodeRows = searchOutput.stats.rows

        let ranked = searchOutput.results
        guard !ranked.isEmpty else {
            stats.totalSeconds = ProcessInfo.processInfo.systemUptime - stepStart
            let fallback = prevTop1.isEmpty ? committedText : prevTop1
            history.append(Snapshot(rawKeys: rawKeys, keyLen: keyLen, committedText: committedText,
                                    committedKeyPos: committedKeyPos, prevTop1: prevTop1,
                                    prevTailPaths: prevTailPaths,
                                    prefixSnapshot: generator.model.batch.capturePrefixSnapshot()))
            return StepOutput(top1: fallback, candidates: [], committedText: committedText,
                              committedKeyPos: committedKeyPos, extraModelScores: [:], stats: stats)
        }

        let rescoreStart = ProcessInfo.processInfo.systemUptime
        let skipGated = policy.rescoreTopK > 0 && policy.rescoreSkipMargin > 0
            && (ranked.count <= 1 || (ranked[0].score - ranked[1].score) >= policy.rescoreSkipMargin)
        let activeRanked: [ChineseConstrainedGeneration.Result]
        if policy.rescoreTopK > 0 && !skipGated {
            activeRanked = Array(ranked.prefix(min(policy.rescoreTopK, ranked.count)))
        } else {
            activeRanked = ranked
        }
        let cands = activeRanked.map(\.text)
        var allTexts: [String] = skipGated ? [] : cands
        var seenTexts = Set(allTexts)
        var extraIndices: [(text: String, index: Int)] = []
        for extra in extraRescoreTexts where !extra.isEmpty {
            if let existing = allTexts.firstIndex(of: extra) {
                extraIndices.append((extra, existing))
            } else if seenTexts.insert(extra).inserted {
                extraIndices.append((extra, allTexts.count))
                allTexts.append(extra)
            }
        }
        let allScores: [Double]?
        if allTexts.isEmpty {
            allScores = []
            stats.rescoreSkipped = true
        } else {
            if skipGated { stats.rescoreSkipped = true }
            allScores = try? scorer.scores(context: ctx, candidates: allTexts, cancelled: cancelled)
            // Stopped before the weighing: an unweighed order must not be what
            // later keys build on (`prevTop1`, the committed text, the snapshot).
            if allScores == nil, cancelled() { throw ChineseConstrainedGeneration.Failure.cancelled }
        }
        stats.rescoreSeconds = ProcessInfo.processInfo.systemUptime - rescoreStart

        var extraModelScores: [String: Double] = [:]
        if let allScores, allScores.count == allTexts.count {
            for item in extraIndices where allScores[item.index].isFinite {
                extraModelScores[item.text] = allScores[item.index]
            }
        }

        let prevPrefix = prevTop1.count >= 2 ? String(prevTop1.dropLast()) : ""
        var candidates: [Candidate] = []
        candidates.reserveCapacity(activeRanked.count)
        let fits = !skipGated && (allScores.map { $0.count == allTexts.count && $0.prefix(activeRanked.count).allSatisfy(\.isFinite) } ?? false)
        for (i, item) in activeRanked.enumerated() {
            let lm = fits ? allScores![i] : nil
            let raw = item.score + (lm.map { policy.rescoreWeight * $0 } ?? 0.0)
            var eff = raw
            let fullText = committedText + item.text
            if policy.hysteresisEta > 0 && !prevPrefix.isEmpty && fullText.hasPrefix(prevPrefix) {
                eff += policy.hysteresisEta
            }
            candidates.append(Candidate(
                fullText: fullText,
                tailText: item.text,
                tailTokens: item.tokens,
                taskScore: item.score,
                modelScore: lm,
                rawScore: raw,
                effectiveScore: eff
            ))
        }
        // Stable descending sort by effectiveScore (matches Python's Timsort).
        candidates = candidates.enumerated().sorted { a, b in
            a.element.effectiveScore != b.element.effectiveScore
                ? a.element.effectiveScore > b.element.effectiveScore
                : a.offset < b.offset
        }.map(\.element)

        let top1 = candidates[0].fullText
        prevTop1 = top1
        prevTailPaths = candidates.prefix(6).map(\.tailTokens)

        // Attempt consensus sliding commit AFTER emitting current keystroke prediction.
        let committedNow = trySlideCommit(activeKeys: activeKeys, cuts: cuts, reranked: candidates)
        if committedNow {
            stats.didSlideCommit = true
            // Eagerly extend the KV prefix cache with the newly committed context so
            // `extend_prefix` cost is accounted for right here (and reused on the next key).
            let extStart = ProcessInfo.processInfo.systemUptime
            let nextCtx = currentContext(tailKeys: "")
            if let nextParts = try? ChineseConstrainedGeneration.taskPromptParts(
                context: nextCtx, keys: "a", tokenizer: generator.tokenizer) {
                _ = try? generator.model.prefix(nextParts.contextPrefix)
            }
            stats.extendPrefixSeconds += ProcessInfo.processInfo.systemUptime - extStart
        }
        stats.committedChars = committedText.count
        stats.totalSeconds = ProcessInfo.processInfo.systemUptime - stepStart

        history.append(Snapshot(rawKeys: rawKeys, keyLen: keyLen, committedText: committedText,
                                committedKeyPos: committedKeyPos, prevTop1: prevTop1,
                                prevTailPaths: prevTailPaths,
                                prefixSnapshot: generator.model.batch.capturePrefixSnapshot()))
        return StepOutput(top1: top1, candidates: candidates, committedText: committedText,
                          committedKeyPos: committedKeyPos, extraModelScores: extraModelScores, stats: stats)
    }

    private func trySlideCommit(activeKeys: String, cuts: [Int], reranked: [Candidate]) -> Bool {
        guard policy.maxActiveSyllables > 0, !reranked.isEmpty else { return false }
        guard cuts.count > policy.maxActiveSyllables else { return false }

        let topRaw = reranked.map(\.rawScore).max() ?? -.infinity
        var contenders = reranked.filter { topRaw - $0.rawScore <= policy.commitMargin }.map(\.tailText)
        if contenders.isEmpty { contenders = [reranked[0].tailText] }

        var lcp = Array(contenders[0])
        for cand in contenders.dropFirst() {
            let chars = Array(cand)
            var k = 0
            let lim = min(lcp.count, chars.count)
            while k < lim && lcp[k] == chars[k] { k += 1 }
            lcp = Array(lcp.prefix(k))
            if lcp.isEmpty { break }
        }

        let minTailStart = cuts[max(0, cuts.count - policy.minLookaheadSyllables - 1)]
        let bestCand = reranked[0].tailText
        guard let ends = Self.alignCharsToKeys(keys: activeKeys, output: bestCand, lexicon: generator.lexicon) else {
            return false
        }

        var commitChars = 0
        if !lcp.isEmpty {
            let lim = min(lcp.count, ends.count)
            for i in 1...lim {
                if ends[i - 1] <= minTailStart {
                    commitChars = i
                } else {
                    break
                }
            }
        }
        if commitChars == 0 && policy.allowForcedCommit && cuts.count >= policy.maxActiveSyllables + 2 {
            let fallbackTail = cuts[max(0, cuts.count - policy.minLookaheadSyllables - 2)]
            for i in 1...ends.count {
                if ends[i - 1] <= fallbackTail {
                    commitChars = i
                } else {
                    break
                }
            }
        }
        guard commitChars > 0 else { return false }

        let pieceText = String(bestCand.prefix(commitChars))
        var commitKeyEnd = ends[commitChars - 1]
        let activeBytes = Array(activeKeys.utf8)
        while commitKeyEnd < activeBytes.count && activeBytes[commitKeyEnd] == 39 {
            commitKeyEnd += 1
        }
        guard commitKeyEnd > 0 && commitKeyEnd < activeBytes.count else { return false }

        committedText += pieceText
        committedKeyPos += commitKeyEnd
        prevTailPaths = []
        return true
    }
}
