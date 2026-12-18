"""Create instrumented copies outside Sources for the M7 replay only."""
from pathlib import Path
import sys

root, out = map(Path, sys.argv[1:])
src = root / "Sources/VimeCore/Chinese"
out.mkdir(exist_ok=True, parents=True)
assert not out.resolve().is_relative_to(root.resolve() / "Sources")

def overlay(name, changes):
    text = (src / name).read_text()
    for anchor, addition in changes:
        if text.count(anchor) != 1:
            raise ValueError(anchor)
        text = text.replace(anchor, addition)
    (out / name).write_text(text)

overlay("ChineseCandidateList.swift", [
    ("if next.count >= 5, previous.count >= 3,", 'if ProcessInfo.processInfo.environment["M7_PAIR"] != "0", next.count >= 5, previous.count >= 3,')
])
overlay("ChineseCandidateRanking.swift", [
    ("func slots(_ candidates: [RimeCandidate],", "func slots(_ candidates: [RimeCandidate], candidateLimit: Int = candidateLimit,")
])
overlay("ChineseInputSession.swift", [
    ("if pauseUpdate {", 'if pauseUpdate && ProcessInfo.processInfo.environment["M7_STEADY"] != "0" {'),
    ("var rankingWindow = ChineseCandidateRanking.window", """private let experiment = ProcessInfo.processInfo.environment["M7_MODE"]
    var rankingWindow = ChineseCandidateRanking.window"""),
    ("let slots = ranks ? ChineseCandidateRanking.slots(\n            next.candidates,", """let expand = experiment == "D" || (experiment == "E"
            && next.candidates.first?.genuine.count == 1
            && generationContext.unicodeScalars.last?.properties.isIdeographic == true)
        let slots = ranks ? ChineseCandidateRanking.slots(
            next.candidates, candidateLimit: expand ? 16 : ChineseCandidateRanking.candidateLimit,"""),
    ("var rankingWindow = ChineseCandidateRanking.window", """var rankingWindow = ChineseCandidateRanking.window
    var probePool = [String]()
    var probeScored = [String]()
    var probeFinished: Double?
    var probeMissed = false
    var probeUsed = false"""),
    ("let ranks = usesModel && !radical", """probePool = next.candidates.map(\\.genuine)
        probeScored = []
        probeFinished = nil
        probeMissed = false
        probeUsed = false
        let ranks = usesModel && !radical"""),
    ("round.missedWindow = true", "self.probeMissed = true\n                round.missedWindow = true"),
    ("ChineseCandidateRanking.score(texts,", "probeScored = texts\n        ChineseCandidateRanking.score(texts,"),
    ("if self.round === round, !round.missedWindow {", """if self.sent == sequence, scores != nil { self.probeFinished = ProcessInfo.processInfo.systemUptime }
            if self.round === round, !round.missedWindow {"""),
    ("KeyboardPerformance.record(.candidateModelUsed,", "probeUsed = true\n            KeyboardPerformance.record(.candidateModelUsed,")
])
