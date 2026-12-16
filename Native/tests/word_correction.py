"""Exercise the Swift word-correction gate with controlled dictionary paths."""
from pathlib import Path
import re
import subprocess
import sys
import tempfile

replay, compiler, fixture = sys.argv[1:]
cases = []
entries = set()
for line in Path(fixture).read_text(encoding="utf8").splitlines():
    typed, literal, spelling, word, enabled = line.split("\t")
    for syllable, text in zip(typed.split(), literal.split()):
        entries.add(f"zh\t{syllable}\t{text}\t100")
    entries.add(f"zh\t{spelling}\t{word}\t20")
    cases.append((typed.replace(" ", ""), literal.replace(" ", ""), word, enabled == "1"))

with tempfile.TemporaryDirectory() as folder:
    source, pack = Path(folder) / "words.tsv", Path(folder) / "words.vdict"
    source.write_text("\n".join(sorted(entries)) + "\n", encoding="utf8")
    subprocess.run([compiler, source, pack], check=True)
    for keys, literal, word, enabled in cases:
        def run(*extra):
            return subprocess.check_output([replay, pack, "zh", ":options=16391", *keys, *extra],
                                           encoding="utf8").split("\tcommit=")[-1]

        final = run()
        rows = re.findall(r"^  \[\d+\] (.+) / .+  keys=(\d+)", final, re.M)
        assert rows[0] == (literal, str(len(keys))), keys
        assert ((word, str(len(keys))) in rows) == enabled, keys
        if enabled:
            assert run(":choose=" + word).startswith(word + "\tpreedit=\n"), keys
