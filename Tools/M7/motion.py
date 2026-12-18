from pathlib import Path
import hashlib
import json
import sys

# ChineseSpecialConversions displays the current HH:mm for shijian.
# Keep the slot and its presence observable, ignoring only the minute value.
clock = {hashlib.sha256(json.dumps([f"{h:02}:{m:02}"]).encode()).hexdigest()[:24]
         for h in range(24) for m in range(60)}

pairs = "--pairs" in sys.argv

def load(path):
    rows = list(map(json.loads, Path(path).read_text().splitlines()))
    keys = [(i,n,t) for i in range(1,25) for n in (False,True) for t in (False,True)]
    if pairs:
        keys += [(i,False,t) for i in range(25,61) for t in (False,True)]
    if [(r["id"],r["nine"],r["typo"]) for r in rows] != keys:
        raise ValueError("Missing or reordered cases")
    for row in rows:
        if row["id"] == 5 and not row["nine"] and not row["typo"]:
            for frame in row["frames"]:
                for i, digest in enumerate(frame):
                    if digest in clock:
                        frame[i] = "clock"
    return rows

def movement(r):
    frames = r["frames"]
    distances = [abs(i - b.index(text)) for a,b in zip(frames, frames[1:])
                 for i,text in enumerate(a) if text in b and text != b[i]]
    replaced = sum(x != y for a,b in zip(frames, frames[1:]) for x,y in zip(a,b))
    return len(distances), sum(distances), sum(d > 1 for d in distances), replaced

a,b = map(load,sys.argv[1:3])
for rows in (a,b):
    if pairs:
        for label,group in (("original",rows[:96]), ("additional",rows[96:])):
            print(label, "motion", list(map(sum,zip(*map(movement, group)))),
                  "hits", [sum(0 < r["ranks"][-1] <= k for r in group) for k in (1,2,3,5)])
    print("Changes, selections",sum(len(r["frames"]) > 1 for r in rows),sum(r["selected"] >= 0 for r in rows))
    print("Moved, distance, moved >1, different slots",list(map(sum,zip(*map(movement, rows)))))
    for typo in (False,True):
        print("typo",typo,"top 1/2/3/5", [sum(0 < r["ranks"][-1] <= k for r in rows if r["typo"]==typo) for k in (1,2,3,5)])
for x,y in zip(a,b):
    f,g = x["frames"][-1],y["frames"][-1]
    if x["frames"][0]!=y["frames"][0] or x["tail"]!=y["tail"] or any(sorted(f[:k])!=sorted(g[:k]) for k in ((1,2,5) if pairs else (1,3,5))):
        raise ValueError(("Unpaired or membership drift",x["id"],x["nine"],x["typo"]))
    if pairs and f != g and (len(f) != 5 or g != [f[0],f[1],f[3],f[4],f[2]]):
        raise ValueError(("Unexpected movement", x["id"]))
    if f!=g:
        print(x["id"],x["nine"],x["ranks"],y["ranks"],movement(x),movement(y))

if pairs and any(x["ranks"][-1] != y["ranks"][-1] for x,y in zip(a,b)):
    raise ValueError("A labelled target changed rank; review secondary correction placement")
if any(y["ranks"][-1] != x["ranks"][-1] for x,y in zip(a,b)):
    print("Review changed target ranks before accepting the experiment")
metric = 2 if pairs else 0
if sum(movement(r)[metric] for r in b) >= sum(movement(r)[metric] for r in a):
    raise ValueError("No reduction in moved words")
