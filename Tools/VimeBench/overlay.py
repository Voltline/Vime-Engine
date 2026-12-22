"""Only instrument SwiftPM source copies. Fail if the pinned hooks move."""
from pathlib import Path
import sys

out = Path(sys.argv[1])
src = Path("Sources/VimeCore/Chinese")
for name, substitutions in {
    "ChinesePersonalRankingCache.swift": [
        ("shared = ChinesePersonalRankingCache(directory: ChinesePersonalRankingCache.defaultDirectory())",
         "shared = ChinesePersonalRankingCache(directory: nil)")],
    "ChineseCandidateRanking.swift": [
        ("static let candidateLimit = 8", 'static let candidateLimit = ["V3","V6"].contains(CommandLine.arguments[1]) ? 16 : 8'),
        ("static let placePenalty = 1.0", 'static let placePenalty = ["V6": 0.5, "V4": 0.5, "V5": 2.0][CommandLine.arguments[1]] ?? 1.0')]
}.items():
    text = (src / name).read_text()
    for old, new in substitutions:
        if text.count(old) != 1:
            raise ValueError(old)
        text = text.replace(old, new)
    (out / name).write_text(text)

# Build an opt-in pressure experiment without changing the app's cache or archive.
cache = out/'ChinesePersonalRankingCache.swift'
text = cache.read_text()
for old, new, n in [
    ('private var loaded = false', '''private var loaded = false
    var adaptiveAdmission = false
    private var trials: [Int: Trial] = [:]''', 1),
    ('entriesByKey.removeAll()', 'entriesByKey.removeAll()\n        trials.removeAll()', 2),
    ('let entry = Entry(ctxHash: ctxHash, surface: surface, evidence: weight, confirmations: 1, updatedAt: ts)',
     '''let prior = adaptiveAdmission ? restoreTrial(key, now: ts) : nil
            let entry = Entry(ctxHash: ctxHash, surface: surface, evidence: weight + (prior ?? 0),
                              confirmations: prior == nil ? 1 : 2, updatedAt: ts)''', 1),
    ('totalEvidenceByContext[ctxHash, default: 0] += weight',
     'totalEvidenceByContext[ctxHash, default: 0] += entry.evidence', 1),
    ('entriesByKey = strongest(entriesByKey, keeping: Policy.maximumEntries, now: ts, halfLife: parameters.halfLife)',
     '''if adaptiveAdmission { retainRecent(now: ts) }
        else { entriesByKey = strongest(entriesByKey, keeping: Policy.maximumEntries, now: ts, halfLife: parameters.halfLife) }''', 1),
]:
    if text.count(old) != n:
        raise ValueError(old)
    text = text.replace(old, new)
cache.write_text(text + '\n' + Path(__file__).with_name('Admission.swift').read_text())

# V7 decides once per ranking request, before model execution. Never read gold or final length.
ranking = out/'ChineseCandidateRanking.swift'
text = ranking.read_text()
for old, new in [
    ('var initials: Set<Int> = []', 'var initials: Set<Int> = []\n        var abbreviated = false'),
    ('penalized: (String) -> Bool =', 'abbreviated: Bool = false, penalized: (String) -> Bool ='),
    ('var slots = Slots()', 'var slots = Slots()\n        slots.abbreviated = abbreviated'),
    ('guard counted < candidateLimit', 'guard counted < (abbreviated ? 16 : candidateLimit)'),
    ('initialsCost : placePenalty *', 'initialsCost : (slots.abbreviated ? 0.5 : placePenalty) *'),
]:
    if text.count(old) != 1:
        raise ValueError(old)
    text = text.replace(old, new)
ranking.write_text(text)
session = (src/'ChineseInputSession.swift').read_text()
hook = 'next.candidates,\n            sentenceLimit: sentenceLimit,\n            penalized:'
if session.count(hook) != 1:
    raise ValueError(hook)
session = session.replace(hook, '''next.candidates,
            sentenceLimit: sentenceLimit,
            abbreviated: CommandLine.arguments[1] == "V7" && !nineKey && keyed == nil
                && (2...4).contains(next.input.utf8.count)
                && next.input.allSatisfy { "bpmfdtnlgkhjqxrzcsyw".contains($0) }
                && !["zh","ch","sh"].contains(next.input),
            penalized:''')
(out/'ChineseInputSession.swift').write_text(session)
