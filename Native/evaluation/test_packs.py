import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools"))
from language_pack import DIGITS, FINALS, time_phrases, double_pinyin, toneless, zhuyin, jamo


class ReadingTests(unittest.TestCase):
    def test_korean(self):
        self.assertEqual(jamo("한글"), "ㅎㅏㄴㄱㅡㄹ")
        self.assertEqual(jamo("닭과"), "ㄷㅏㄹㄱㄱㅗㅏ")

    def test_pinyin(self):
        self.assertEqual(toneless("lǚ"), "lv")
        self.assertEqual("nihao".translate(DIGITS), "64426")

    def test_zhuyin(self):
        for reading, expected in [("ni", "ㄋㄧ"), ("hao", "ㄏㄠ"), ("zhong", "ㄓㄨㄥ"),
                                  ("qing", "ㄑㄧㄥ"), ("yi", "ㄧ"), ("yue", "ㄩㄝ"),
                                  ("xiong", "ㄒㄩㄥ"), ("juan", "ㄐㄩㄢ"), ("shi", "ㄕ")]:
            self.assertEqual(zhuyin(reading), expected)

    def test_time_expressions_need_context_on_both_sides(self):
        words = {"今天": 60000, "下午": 21000, "中午": 6000, "今天去": 500, "今天有": 970,
                 "下午去": 175, "今天下午": 5000}
        inferred = time_phrases(words, {}, {})
        self.assertGreater(inferred["今天中午去"], 0)
        self.assertNotIn("今天中午有", inferred)
        self.assertNotIn("今天下午", inferred)
        self.assertNotIn("明天中午", inferred)

    def test_shuangpin(self):
        self.assertEqual(set(FINALS), {"flypy", "ziranma", "abc", "mspy", "sogou", "pyjj"})
        for scheme, code in [("flypy", "hc"), ("ziranma", "hk"), ("mspy", "hk"),
                             ("sogou", "hk"), ("abc", "hk"), ("pyjj", "hd")]:
            self.assertEqual(double_pinyin("hao", scheme), code)
        self.assertEqual(double_pinyin("qing", "mspy"), "q;")
        self.assertEqual(double_pinyin("zhong", "abc"), "as")
