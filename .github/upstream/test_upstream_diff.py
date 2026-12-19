import json
from pathlib import Path
import subprocess
import tempfile
import unittest

import upstream_diff as review


class ReviewTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.repo = self.root / "fixture.git"
        subprocess.run(["git", "init", "-q", "--bare", str(self.repo)], check=True)
        self.git("config", "user.name", "Fixture")
        self.git("config", "user.email", "fixture@example.invalid")
        self.tree = self.git("mktree", input="")
        self.a = self.commit("start")
        self.b = self.commit("left", self.a)
        self.c = self.commit("right", self.a)
        self.end = self.commit("merge", self.b, self.c)

    def git(self, *args, **kwargs):
        return subprocess.run(["git", "-C", str(self.repo), *args], check=True,
                              text=True, stdout=subprocess.PIPE, **kwargs).stdout.strip()

    def commit(self, message, *parents):
        flags = [item for parent in parents for item in ("-p", parent)]
        return self.git("commit-tree", self.tree, *flags, "-m", message)

    def test_full_history_and_empty_range(self):
        self.assertCountEqual(review.history(self.repo, self.a, self.end), [self.b, self.c, self.end])
        self.assertEqual(review.history(self.repo, self.end, self.end), [])

    def test_divergence_stops(self):
        with self.assertRaises(ValueError):
            review.history(self.repo, self.b, self.c)

    def test_review_coverage(self):
        revs = review.history(self.repo, self.a, self.end)
        header = f"<!-- from rime {self.a} -->\n<!-- reviewed rime {self.end} -->\n"
        rows = [f"| {r} | covered | test case |\n" for r in revs]
        draft = header + "".join(rows)
        review.verify(draft, "rime", self.a, self.end, revs)
        for bad in (header, draft + rows[0], draft.replace("covered", "TODO"),
                    draft.replace(self.b, self.a), draft.replace("rime", "azookey"),
                    draft.replace("test case", "")):
            with self.assertRaises(ValueError):
                review.verify(bad, "rime", self.a, self.end, revs)

    def test_metadata_drift(self):
        lock = review.validate(review.ROOT)
        for path in ["Package.swift", "Package.resolved", "Dependencies/VimeRime/UPSTREAM.md",
                     "Dependencies/AzooKey/UPSTREAM.md"]:
            dest = self.root / path
            dest.parent.mkdir(parents=True, exist_ok=True)
            dest.write_bytes((review.ROOT / path).read_bytes())
        reports = self.root / "Docs/Upstream/Reviews"
        reports.mkdir(parents=True)
        for spec in lock.values():
            dest = reports / spec["report"]
            dest.write_bytes((review.ROOT / "Docs/Upstream/Reviews" / spec["report"]).read_bytes())
        file = self.root / ".github/upstream/Upstream.lock"
        file.parent.mkdir(parents=True)
        for name in lock:
            for field in ("source_revision", "reviewed_through"):
                changed = json.loads(json.dumps(lock))
                changed[name][field] = "0" * 40
                file.write_text(json.dumps(changed))
                with self.assertRaises(ValueError):
                    review.validate(self.root)
