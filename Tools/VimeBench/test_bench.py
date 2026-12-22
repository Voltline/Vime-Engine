import json
from pathlib import Path
import tempfile
import unittest

import analyze as bench
from policy import simulate


def row(*frames):
    return dict(group=0,context=0,variant='V1',layout='full',chars=2,pending=False,
                keys=[[dict(ms=t,ids=ids,leadLength=2) for t,ids in frames]])


class BenchTests(unittest.TestCase):
    def test_cases(self):
        for name,expected in [('cases.txt',60),('phrases.txt',18)]:
            path = Path(__file__).with_name(name)
            words = set()
            for line in path.read_text().splitlines():
                if line.startswith('#'):
                    continue
                word,*reading,known,novel = line.split()
                self.assertEqual(len(word),len(reading))
                self.assertNotIn(word,words)
                self.assertTrue(all(s.isascii() and s.isalpha() and s.islower() for s in reading))
                if name=='cases.txt':
                    self.assertNotEqual(known[-2:],novel[-2:])
                words.add(word)
            self.assertEqual(len(words),expected)

    def test_missing_target_counts_as_failure(self):
        r = row((1,[1,2]))
        a = simulate(r,r,'correct',7)
        self.assertEqual(a.unnoticed + a.unresolved,1)
        self.assertEqual(bench.metrics(r)['top20'],0)

    def test_final_change_same_key(self):
        r = row((1,[0,1]),(103,[1,0]))
        m = bench.metrics(r)
        self.assertEqual([m[k] for k in ['first','top1','top5','late_changes']], [1,0,1,1])
        r['keys'] = [[f] for f in r['keys'][0]]
        self.assertEqual(bench.metrics(r)['strip_changes'],0)

    def test_nested_degradation(self):
        data = {(i,0,'full'):row((1,[0,1])) for i in range(1000)}
        scores = [sum(bench.metrics(r)['top1'] for r in bench.diagnose(data,v).values())
                  for v in ('top5','top15')]
        self.assertGreater(scores[0],scores[1])
        self.assertTrue(all(bench.last(r)[0]==0 for r in data.values()))

    def test_pairing(self):
        self.assertEqual(bench.interval([0.,0.],[[0,1],[1,0]]),(0.,0.,0.))
        r = row((1,[1,0]))
        self.assertEqual(simulate(r,r,'browse',8),simulate(r,r,'browse',8))

    def test_matrix(self):
        with tempfile.TemporaryDirectory() as d:
            path = Path(d)/'sample.jsonl'
            lines = [json.dumps(dict(row(),context=i,layout=m)) for i in [0,1] for m in bench.MODES]
            path.write_text('\n'.join(lines))
            self.assertEqual(len(bench.load(path,'V1',1)),12)
            for invalid in [lines[:-1],lines+lines[:1]]:
                path.write_text('\n'.join(invalid))
                with self.assertRaises(ValueError):
                    bench.load(path,'V1',1)

    def test_recovery_is_measured(self):
        miss,hit = row(),row((5,[0]))
        a = simulate(miss,hit,'word',1)
        self.assertEqual((a.unresolved,a.retry,a.taps),(0,1,1))
        self.assertEqual(bench.metrics(miss)['empty'],1)


if __name__=='__main__':
    unittest.main()
