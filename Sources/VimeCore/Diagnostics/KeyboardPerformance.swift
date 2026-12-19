import Foundation

/// Opt-in, bounded in-process timing. Stores durations only, never key values or
/// host text; disabled in normal operation. Converter measurements are thread safe.
public nonisolated enum KeyboardPerformance {
    public enum Stage: String, CaseIterable, Sendable {
        case emojiDecode, emojiVisibleDecode, symbolCellConfiguration, symbolHeaderUpdate
        case nativeNextWords
        case touchDownToVisual, touchUpToType, typeToMarked
        case candidateRequestToResult, candidateCompute, resultToCandidateUI, candidateUIUpdate
        // Accepted initial lists are measured through layout; cancelled requests
        // have a separate series and never inflate that interaction percentile.
        case inputToCandidateInteractive, candidateRequestCancelled
        case candidateButtonConfiguration, candidateTitleMeasurement, candidatePublication
        case candidateWidthCacheLookup, candidateTextLayout, candidateWidthCacheInsert
        case candidatePresentationPreparation
        // Counts describe model opportunities, not whether its preferred order
        // differs from the dictionary. Recorded only during opt-in profiling.
        case candidateModelEligible, candidateModelWindowAvailable, candidateModelScoringStarted
        case candidateModelRefinementReady, candidateModelUsed, candidateModelOrderChanged
        case candidateModelInitialPreparationExpired, candidateModelRefinementPreparationExpired
        case correctionCompute, correctionRequestToResult
        case baseConversion, candidateReranking, classicTypo, experimentalTypo, contextEvaluation
        case lexiconLookup, prefixConversion
        case lmCandidateScoring, lmNextWords, lmNextWordScoring, personalization, learningAcceptance
        case lmScoringPrediction, lmScoringPrefixReuse, lmScoringTokenization, lmScoringTokenReuse
        case suggestionFinalRankingSkipped
        case candidateQueueWait, modelQueueWait, supplementaryQueueWait, learningPersistence, learningLockWait
        // Chinese: from Rime's new list to showing it, while it waits for the model.
        case chineseRankingWait
        // Chinese key path, split for per-key timing: waiting on Rime's serial
        // queue, running the command, lookups and continuations that share
        // the queue, the hop back to main, and main-thread work before ranking.
        case rimeQueueWait, rimeCommand, rimeLookupStep, rimeContinuations, rimeMainHop, rimeLookupSchemaSwitch
        case chineseReceive, chineseSuggestionRequest, chineseRoundPreparation
        // A key whose candidates never became current before the next key:
        // still waiting on Rime, on the model round, or neither.
        case chineseSupersededAwaitingRime, chineseSupersededAwaitingModel, chineseSupersededOther
        // Work on the shared model queue: the wait before candidate scoring
        // starts, and the sentence generation and correction runs it shares the queue with.
        case chineseScoringQueueWait, chineseModelGeneration, chineseModelCorrection
        // A generated sentence reached the candidates (leading them, or not).
        case chineseGenerationShown, chineseGenerationLeads
        // Why a Chinese list showed without waiting for the model: the same
        // list as before, 拆字, a caret inside the input, a cold model, no
        // sentence from Rime, a first sentence the model may not move (a
        // learned phrase, one covering part of the input, or otherwise), too
        // few candidates to reorder, or a round only for mixed input.
        case chineseModelSkipSameList, chineseModelSkipRadical, chineseModelSkipCaret, chineseModelSkipCold
        case chineseModelSkipNoSentence, chineseModelSkipFirstUserPhrase, chineseModelSkipFirstPartial
        case chineseModelSkipFirstOther, chineseModelSkipFewCandidates, chineseModelSkipMixedOnly
        // English glide typing: from lifting the finger to the word chosen.
        case glideRecognition
    }

    /// Receives every recorded interval as it ends: its stage and its start
    /// and end on the `systemUptime` clock. Called on the recording thread.
    public typealias SpanSink = @Sendable (Stage, _ start: TimeInterval, _ end: TimeInterval) -> Void

    private final class Storage: @unchecked Sendable {
        let lock = NSLock()
        var enabled = false
        var sink: SpanSink?
        var samples: [Stage: [Double]] = [:]
        var totalCounts: [Stage: UInt64] = [:]
        var windows: [Stage: Window] = [:]
    }

    /// Whole-window count/mean/max plus a bounded tail for percentiles. Keeping
    /// totals separately avoids treating the last 256 calls as a lifetime count.
    private struct Window {
        var count: UInt64 = 0
        var sum = 0.0
        var maximum = 0.0
        var tail: [Double] = []

        mutating func append(_ value: Double) {
            count += 1
            sum += value
            maximum = max(maximum, value)
            if tail.count == 256 { tail.removeFirst() }
            tail.append(value)
        }
    }
    private static let storage = Storage()

    /// Lets a host collect per-key timings; nil stops it. Spans arrive only
    /// while recording is enabled.
    public static func setSpanSink(_ sink: SpanSink?) {
        storage.lock.lock(); defer { storage.lock.unlock() }
        storage.sink = sink
    }

    public static func configure(enabled: Bool, reset: Bool = false) {
        storage.lock.lock(); defer { storage.lock.unlock() }
        storage.enabled = enabled
        if reset {
            storage.samples = [:]
            storage.totalCounts = [:]
            storage.windows = [:]
        }
    }

    public static func start() -> TimeInterval? {
        storage.lock.lock()
        let enabled = storage.enabled
        storage.lock.unlock()
        return enabled ? ProcessInfo.processInfo.systemUptime : nil
    }

    public static func record(_ stage: Stage, since start: TimeInterval?) {
        guard let start else { return }
        let end = ProcessInfo.processInfo.systemUptime
        let milliseconds = (end - start) * 1000
        storage.lock.lock()
        guard storage.enabled else { storage.lock.unlock(); return }
        let sink = storage.sink
        defer { sink?(stage, start, end) }
        defer { storage.lock.unlock() }
        // Mutate the stored tail directly. A local array copy followed by
        // append triggers CoW allocation for every instrumented cell/glyph.
        if storage.samples[stage, default: []].count == 256 { storage.samples[stage]?.removeFirst() }
        storage.samples[stage, default: []].append(milliseconds)
        storage.totalCounts[stage, default: 0] += 1
        storage.windows[stage, default: Window()].append(milliseconds)
    }

    static func report() -> [String: [String: Double]] {
        storage.lock.lock(); defer { storage.lock.unlock() }
        return Dictionary(uniqueKeysWithValues: storage.samples.map { stage, values in
            let sorted = values.sorted()
            return (stage.rawValue, ["count": Double(values.count), "totalCount": Double(storage.totalCounts[stage, default: 0]),
                "meanMs": values.reduce(0, +) / Double(values.count),
                "p95Ms": sorted[min(sorted.count - 1, Int(Double(sorted.count - 1) * 0.95))], "maxMs": sorted.last!])
        })
    }

    /// Drains only interval aggregates; the usual report remains available.
    /// p95TailMs covers the most recent 256 calls in this interval, while
    /// windowCount/meanMs/maxMs cover every call since the previous drain.
    static func takeWindowReport() -> [String: [String: Double]] {
        storage.lock.lock(); defer { storage.lock.unlock() }
        let result = Dictionary(uniqueKeysWithValues: storage.windows.map { stage, window in
            let sorted = window.tail.sorted()
            return (stage.rawValue, ["windowCount": Double(window.count),
                "totalCount": Double(storage.totalCounts[stage, default: 0]),
                "percentileSampleCount": Double(sorted.count),
                "meanMs": window.sum / Double(window.count),
                "p95TailMs": sorted[min(sorted.count - 1, Int(Double(sorted.count - 1) * 0.95))],
                "maxMs": window.maximum])
        })
        storage.windows = [:]
        return result
    }
}
