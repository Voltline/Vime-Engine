"""Read-only upstream review. Only fetch into a separate bare Git cache."""
import argparse
import json
import os
from pathlib import Path
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]
SOURCES = {
    "rime": "https://github.com/rime/librime.git",
    "azookey": "https://github.com/azooKey/AzooKeyKanaKanjiConverter.git",
}
SHA = r"[0-9a-f]{40}"


def require(condition, message):
    if not condition:
        raise ValueError(message)


def git(repo, *args):
    return subprocess.check_output(["git", "-C", str(repo), *args], text=True).strip()


def validate(root):
    lock = json.loads((root / ".github/upstream/Upstream.lock").read_text())
    require(lock.keys() == SOURCES.keys(), "Expected rime and azookey")
    for name, spec in lock.items():
        require(spec["url"] == SOURCES[name], f"{name}: unexpected URL")
        require(re.fullmatch(r"[a-zA-Z0-9][a-zA-Z0-9._/-]*", spec["branch"]), "Invalid branch")
        for field in ("source_revision", "reviewed_through"):
            require(re.fullmatch(SHA, spec[field]), f"{name}: invalid {field}")
        report = spec["report"]
        require(re.fullmatch(r"[a-zA-Z0-9_-]+\.md", report), "Invalid report path")
        body = (root / "Docs/Upstream/Reviews" / report).read_text()
        marker = f"<!-- reviewed {name} {spec['reviewed_through']} -->"
        require(marker in body.splitlines() and "| TODO |" not in body, f"{name}: incomplete review")
    upstream = (root / "Dependencies/VimeRime/UPSTREAM.md").read_text()
    pins = re.findall(r"^\| \[librime\]\(https://github.com/rime/librime\) \| `(" + SHA + ")", upstream, re.M)
    require(pins == [lock["rime"]["source_revision"]], "Rime source pin mismatch")
    az = lock["azookey"]
    url = az["url"][:-4]
    upstream = (root / "Dependencies/AzooKey/UPSTREAM.md").read_text()
    pins = re.findall(r"^\| \[AzooKeyKanaKanjiConverter\]\(" + re.escape(url) + r"\) \| `(" + SHA + ")", upstream, re.M)
    require(pins == [az["source_revision"]], "azooKey source pin mismatch")
    resolved = json.loads((root / "Package.resolved").read_text())["pins"]
    require(not any(p.get("location") == url for p in resolved), "azooKey is vendored; drop its SwiftPM pin")
    return lock


def history(repo, start, end):
    require(re.fullmatch(SHA, start) and re.fullmatch(SHA, end), "Use full commit IDs")
    require(git(repo, "rev-parse", "--is-shallow-repository") == "false", "Shallow cache: fetch full history")
    for rev in (start, end):
        require(git(repo, "cat-file", "-t", rev) == "commit", f"Not a commit: {rev}")
    require(git(repo, "merge-base", start, end) == start, "Diverged history: stop and inspect ancestry")
    return git(repo, "rev-list", "--topo-order", "--reverse", f"{start}..{end}").splitlines()


def verify(text, name, start, end, commits):
    lines = text.splitlines()
    require(f"<!-- from {name} {start} -->" in lines and
            f"<!-- reviewed {name} {end} -->" in lines, "Wrong review range")
    seen = set()
    for line in lines:
        if not re.match(r"^\| " + SHA + r" \|", line):
            continue
        parts = [part.strip() for part in line.strip("|").split("|")]
        require(len(parts) == 3, "Expected commit, decision, evidence")
        rev, decision, evidence = parts
        require(rev not in seen, f"Duplicate {rev}")
        require(decision in {"adopt", "adapt", "covered", "skip", "defer"} and
                evidence and "TODO" not in evidence, f"Missing decision or evidence for {rev}")
        seen.add(rev)
    require(seen == set(commits), "Missing or unrelated commits in review")


def main():
    parser = argparse.ArgumentParser(description=__doc__, epilog="Use --check alone for offline lock validation.")
    parser.add_argument("project", choices=sorted(SOURCES))
    parser.add_argument("--cache", type=Path, required=True, help="Parent of dedicated bare mirrors")
    parser.add_argument("--offline", action="store_true", help="Use last fetched snapshot")
    parser.add_argument("--to", help="Freeze a full target SHA already present in the mirror")
    parser.add_argument("--verify", type=Path, help="Check a filled draft before moving the cursor")
    if sys.argv[1:] == ["--check"]:
        validate(ROOT)
        print("Source pins and review references match.")
        return
    args = parser.parse_args()
    name = args.project
    spec = validate(ROOT)[name]
    repo = args.cache.expanduser().resolve() / (name + ".git")
    if args.offline:
        os.environ["GIT_NO_LAZY_FETCH"] = "1"
    if not repo.exists() and not args.offline:
        subprocess.run(["git", "init", "-q", "--bare", str(repo)], check=True)
        git(repo, "remote", "add", "origin", spec["url"])
    require(repo.is_dir() and git(repo, "rev-parse", "--is-bare-repository") == "true",
            "Expected dedicated bare cache")
    require(git(repo, "config", "remote.origin.url") == spec["url"], "Unexpected cache origin")
    ref = "refs/upstream/snapshot"
    if not args.offline:
        git(repo, "fetch", "--no-tags", "--filter=blob:none", "origin",
            f"refs/heads/{spec['branch']}:{ref}")
    tip = git(repo, "rev-parse", "--verify", ref)
    start = spec["reviewed_through"]
    end = args.to or tip
    if end != tip:
        require(re.fullmatch(SHA, end) and git(repo, "merge-base", end, tip) == end,
                "Target outside upstream history")
    commits = history(repo, start, end)
    if args.verify:
        verify(args.verify.read_text(), name, start, end, commits)
        print(f"Verified coverage of {len(commits)} commits. Lock unchanged.")
        return
    print(f"# {name} · {len(commits)} commits\n")
    print(f"<!-- from {name} {start} -->\n<!-- reviewed {name} {end} -->\n")
    print("| Commit | Decision | Evidence |\n|---|---|---|")
    for rev in commits:
        print(f"| {rev} | TODO | TODO |")
    print("\n## Net changes\n\n```")
    changes = git(repo, "diff", "--no-renames", "--name-status", start, end)
    print(changes)
    print("```")


if __name__ == "__main__":
    try:
        main()
    except (ValueError, OSError, KeyError, TypeError, subprocess.CalledProcessError) as error:
        sys.exit(f"Review stopped: {error}")
