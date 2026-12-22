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
        ("static let candidateLimit = 8", 'static let candidateLimit = CommandLine.arguments[1] == "V3" ? 16 : 8'),
        ("static let placePenalty = 1.0", 'static let placePenalty = ["V4": 0.5, "V5": 2.0][CommandLine.arguments[1]] ?? 1.0')]
}.items():
    text = (src / name).read_text()
    for old, new in substitutions:
        if text.count(old) != 1:
            raise ValueError(old)
        text = text.replace(old, new)
    (out / name).write_text(text)
