"""Standalone migration round trip, including abort before the transaction."""
from pathlib import Path
import json
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools"))
from migrate import migrate

with tempfile.TemporaryDirectory() as directory:
    root = Path(directory)
    store = root / "user.vusr"
    binary = Path(sys.argv[1])
    def source(name, value):
        path = root / name
        path.write_text(value if isinstance(value, str) else json.dumps(value))
        return path

    files = [
        ("zh", source("phrases.json", dict(version=1, entries=[
            dict(pinyin="wei mai", text="微脉")]))),
        ("learned", source("history.txt", "# pinyin\n行\thang\t3\n行\txing\t2\n")),
        ("learned", source("pending.txt", "行\thang\t-1\n")),
        ("ja", source("entries.json", dict(version=1, entries=[
            dict(reading="カナ", surface="仮名", kind="word"),
            dict(reading="かな", surface="カナです", kind="shortcut")]))),
        ("ko", source("personal.json", dict(version=1, words=[
            dict(surface="한글", jamo="ㅎㅏㄴㄱㅡㄹ", count=2),
            dict(surface="한글", jamo="ㅎㅏㄴㄱㅡㄹ", count=3)], bigrams=[dict(prevHash=20)])))
    ]
    report = migrate(files, binary, store, True)
    assert not store.exists() and report["events"] == 8
    assert report["unmapped_context_hashes"] == 1 and report["merged"] == 1
    assert report["registered"] == 2 and report["shortcuts"] == 1
    assert migrate(files, binary, store)["applied"] == 8
    prior = store.read_text()
    assert "\thang\t" not in prior and "\txing\txing\t行\n" in prior
    assert "\twm\twei mai\t微脉\n" in prior and "\tweimai\twei mai\t微脉\n" in prior
    assert "\tかな\tかな\t仮名\n" in prior and "\tかな\tかな\tカナです\n" in prior
    assert "21\t2048\t3\t" in prior and "한글" in prior
    assert migrate(files, binary, store)["replayed"] == 8 and store.read_text() == prior
    corrupt = source("corrupt.json", dict(version=5))
    try:
        migrate([("learned", source("new.txt", "新\txin\t5\n")), ("ja", corrupt)], binary, store)
    except ValueError:
        pass
    else:
        raise AssertionError("unknown archive accepted")
    assert store.read_text() == prior and not list(root.glob("*.tmp.*"))
