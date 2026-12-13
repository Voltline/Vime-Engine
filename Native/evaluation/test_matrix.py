from pathlib import Path
import tempfile
import unittest
from matrix import audit, prepare

CASE = dict(id="first", layout="fullPinyin", actions=["n", "i"], accept=["你"])
TRACE = ("@case 0\nn\tcommit=\tpreedit=n\n  caret=1\n  syllables=\n"
         "i\tcommit=\tpreedit=ni\n  caret=2\n  syllables= ni\n"
         "  [0] 你 / ni  keys=2 cost=4\n  [1] 尼 / ni  keys=2 cost=8\n")


class MatrixTests(unittest.TestCase):
    def test_comparison_includes_positions_order_cost_and_coverage(self):
        self.assertEqual(prepare([CASE]), "zh\tn\ti\n")
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            for name in ("host", "sim"):
                (root / f"{name}-base.txt").write_text(TRACE)
            actual = root / "sim-base.txt"
            def compare():
                return audit([CASE], root, ["host", "sim"], ["base"])
            self.assertEqual(compare()["base"]["sim"]["top1"], 1)
            for changed in (TRACE.replace("caret=1", "caret=0"), TRACE.replace("cost=8", "cost=9"),
                            TRACE.replace("尼", "泥"), TRACE.replace("keys=2", "keys=1"), ""):
                actual.write_text(changed)
                with self.assertRaises(ValueError):
                    compare()

    def test_unscored_and_late_results_are_not_successful_inference(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "host-base.txt").write_text(TRACE)
            for line in ("", "  score=5 us=18 rows=2\n", "  score=0 us=9 rows=2 nan 0\n"):
                (root / "host-zh.txt").write_text(TRACE + line)
                with self.assertRaises(ValueError):
                    audit([CASE], root, ["host"], ["base", "zh"])
