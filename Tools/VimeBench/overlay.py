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
    var compactTrim = false
    private var studyTrials: [Int: Trial] = [:]''', 1),
    ('entriesByKey.removeAll()', 'entriesByKey.removeAll()\n        studyTrials.removeAll()', 2),
    ('static let maximumEntries = 2048', '''static let legacyStudy = ["cache", "Retention-study"].contains(ProcessInfo.processInfo.processName)
        static let maximumEntries = legacyStudy ? 1024 : 2048''', 1),
    ('if trials != nil {', '''if Policy.legacyStudy {
                if adaptiveAdmission, let prior = restoreTrial(key, now: ts) {
                    evidence += prior
                    confirmations = 2
                }
            } else if trials != nil {''', 1),
    ('entriesByKey = strongest(entriesByKey, keeping: parameters.capacity.limit, now: ts, halfLife: parameters.halfLife)',
     '''if adaptiveAdmission { retainRecent(now: ts) }
        else { entriesByKey = strongest(entriesByKey, keeping: parameters.capacity.limit, now: ts, halfLife: parameters.halfLife) }''', 1),
]:
    if text.count(old) != n:
        raise ValueError(old)
    text = text.replace(old, new)
cache.write_text(text + '\n' + Path(__file__).with_name('Admission.swift').read_text())

# V7 runs the shipping policy; isolate the historic controls from it.
session = (src/'ChineseInputSession.swift').read_text()
hook = 'abbreviated: !nineKey'
if session.count(hook) != 1:
    raise ValueError(hook)
(out/'ChineseInputSession.swift').write_text(session.replace(
    hook, 'abbreviated: CommandLine.arguments[1] == "V7" && !nineKey'))
