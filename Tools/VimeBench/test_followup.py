import unittest
from pathlib import Path
import tempfile
import csv
from interaction import calendar, confidence
from compare_pool import hit
from gate_coverage import eligible
from pause import regime


class Followup(unittest.TestCase):
    def test_no_score(self):
        self.assertIsNone(confidence({}, 1))
        pair = [['面条',1,'o',0,0],['面包',2,'o',0,0]]
        self.assertIsNone(confidence(dict(lead='米饭',slots=pair),1))
        self.assertIsNone(confidence(dict(lead='面包',slots=pair,mixedLead=True),1))
        self.assertAlmostEqual(confidence(dict(lead='面条',slots=pair),1),.5)

    def test_guard(self):
        fields = 'festival axis base_top1 med_cap10_pick real_rime_place gold'.split()
        with tempfile.TemporaryDirectory() as d:
            path = Path(d)/'rows.csv'
            with path.open('w') as f:
                writer = csv.writer(f)
                writer.writerow(fields)
                for rank in ('0','','1'):
                    writer.writerow(['元宵','festival_in_window','元肖','元宵',rank,'元宵'])
            r, = calendar(path)
            self.assertEqual((r['n'],r['base'],r['boost'],r['guard']),(3,0,3,1))

    def test_linear(self):
        wide = dict(lm=[0,1],target=1)
        self.assertFalse(hit(wide,2,1,1))
        self.assertTrue(hit(wide,2,.5,1))
        self.assertFalse(hit(wide,1,.5,1))

    def test_prefix_regime_uses_only_current_keys(self):
        syllables = {'ni', 'hao', 'xue'}
        prefixes = {s[:i] for s in syllables for i in range(1, len(s))}
        for keys, expected in [('nihao','full'),('nih','full_partial'),
                               ('nixh','mixed'),('xh','initials')]:
            self.assertEqual(regime(keys,False,syllables,prefixes), expected)
            self.assertEqual(regime(keys,True,syllables,prefixes),'ninekey')

    def test_online_gate(self):
        for key in ("", "d", "ch", "sh", "zh", "shi", "xian", "dfghj", "zxcv", "3", "12", "n'h"):
            self.assertFalse(eligible(key))
        for key in ("df", "bwg", "tsg", "zxcb"):
            self.assertTrue(eligible(key))

    def test_new_words(self):
        def words(name):
            lines = Path(__file__).with_name(name).read_text().splitlines()
            return [s.split()[0] for s in lines if s and not s.startswith('#')]
        fresh = words('transfer.txt')
        self.assertEqual(len(set(fresh)),48)
        self.assertTrue(set(fresh).isdisjoint(words('cases.txt')))
