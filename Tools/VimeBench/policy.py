"""Counterfactual actions over observed menus. All durations are assumptions."""
from dataclasses import dataclass
from random import Random


@dataclass(frozen=True)
class Policy:
    look: float
    depth: int
    space: bool
    notice: float
    patience: float
    early: float


# Vime-M9-Research/Benchmark/sim.py, bench.py. Inputs are crossed with
# spelling instead of sampling a new layout inside an evaluation cell.
USERS = {
    "space": Policy(.25, 2, True, .70, .55, .35),
    "browse": Policy(.90, 5, False, .90, .80, .15),
    "complete": Policy(.60, 3, False, .80, .95, .20),
    "abbrev": Policy(.70, 5, False, .80, .75, .20),
    "phrase": Policy(.40, 3, True, .75, .60, .35),
    "correct": Policy(.65, 4, False, .97, .70, .15),
    "word": Policy(.80, 4, False, .88, .75, .15),
}


@dataclass
class Actions:
    keys: int = 0
    taps: int = 0
    spaces: int = 0
    pages: int = 0
    deletes: int = 0
    looks: int = 0
    scans: int = 0
    jumps: int = 0
    error: int = 0
    unnoticed: int = 0
    unresolved: int = 0
    retry: int = 0

    def parts(self):
        motor = .2 * (self.keys + self.spaces) + .35 * self.taps + .45 * self.pages
        visual = .1 * self.scans
        recovery = .17 * self.deletes + .6 * (self.error - self.unnoticed)
        return motor, visual, recovery, .25 * self.jumps


def simulate(row, full, user, seed):
    # Pre-draw, so a change in one engine's decisions cannot perturb other cases.
    p = USERS[user]
    rng = Random(str((row['group'], row['context'], row['layout'], seed)))
    early, look, page, notice, patience = [rng.random() for _ in range(5)]
    a = Actions()
    for i, frames in enumerate(row['keys']):
        a.keys += 1
        intermediate = i + 1 < len(row['keys'])
        if intermediate and (user == "phrase" or rng.random() >= .35 * p.look):
            continue
        if not frames:
            continue
        frame = frames[0] if early < p.early else frames[-1]
        ids = frame['ids']
        if not ids:
            continue
        if intermediate or not p.space or look < p.look:
            a.looks += 1
            if early < p.early and ids[:5] != frames[-1]['ids'][:5]:
                a.jumps += 1
            a.scans += ids.index(0)+1 if 0 in ids[:p.depth] else min(p.depth, len(ids))
            if 0 in ids[:p.depth]:
                a.taps += 1
                return a
            if intermediate:
                continue
            if page < .30 and 0 in ids:
                a.scans += ids.index(0) + 1 - p.depth
                a.pages += ids.index(0) // 5
                a.taps += 1
                return a
            if row['layout'] in ('mixed', 'initials', 'typo') and patience < p.patience:
                a.deletes += a.keys
                break
        a.spaces += int(p.space)
        a.taps += int(not p.space)
        if ids[0] == 0:
            return a
        a.error = 1
        if notice >= p.notice:
            a.unnoticed = 1
            return a
        a.deletes += frame['leadLength']
        break
    # One recovery attempt, using the observed full spelling trace.
    a.retry = 1
    a.keys += len(full['keys'])
    a.looks += 1
    last = full['keys'][-1]
    ids = last[-1]['ids'] if last else []
    if 0 in ids:
        pos = ids.index(0)
        a.scans += pos + 1
        a.pages += pos // 5
        a.taps += 1
    else:
        a.scans += len(ids)
        a.pages += max(0, (len(ids)-1)//5)
        a.unresolved = 1
    return a
