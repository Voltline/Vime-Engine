"""Instrument a disposable export. Run from an empty temporary directory."""
import json
import re
import shutil
import subprocess
from pathlib import Path

tools = Path(__file__).resolve().parent
repo = tools.parents[1]
source = Path("engine")
source.mkdir()
with subprocess.Popen(
    ["git", "archive", "HEAD", "Package.swift", "Package.resolved", "Sources",
     "Dependencies", "Tests", "AndroidSupport"], cwd=repo, stdout=subprocess.PIPE
) as archive:
    subprocess.run(["tar", "-x", "-C", source], stdin=archive.stdout, check=True)
    if archive.wait():
        raise SystemExit("git archive failed")

name = "AzooKeyKanaKanjiConverter"
checkout = repo / ".build/checkouts" / name
lock_file = source / "Package.resolved"
lock = json.loads(lock_file.read_text())
pin = next(item for item in lock["pins"] if item["identity"] == name.lower())
revision = pin["state"]["revision"]
if subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=checkout, text=True).strip() != revision:
    raise SystemExit("Resolve the pinned converter before running the study")
if subprocess.check_output(["git", "status", "--porcelain"], cwd=checkout):
    raise SystemExit("Study requires a clean upstream checkout")
subprocess.run(["cp", "-cR", checkout, name], check=True)
lock["pins"].remove(pin)
lock_file.write_text(json.dumps(lock, indent=2))

def edit(file, old, new):
    text = file.read_text()
    if old not in text:
        raise SystemExit(f"Review instrumentation for {file}")
    file.chmod(0o644)
    file.write_text(text.replace(old, new, 1))

manifest = source / "Package.swift"
dependency = re.search(r'\.package\(url: "https://github.com/azooKey/[^"]+",\s*revision: "' + revision + r'"\)', manifest.read_text())
if not dependency:
    raise SystemExit("Converter pin differs from the manifest")
edit(manifest, dependency.group(), f'.package(path: "../{name}")')
converter = Path(name) / "Sources/KanaKanjiConverterModule/ConverterAPI/KanaKanjiConverter.swift"
edit(converter, 'public final class KanaKanjiConverter {', '''public final class KanaKanjiConverter {
    public var inspectSentences = false
    public var studySentences: [Candidate] = []''')
edit(converter, 'let bestFiveSentenceCandidates: [Candidate]', '''if inspectSentences {
            studySentences = wholeSentenceUniqueCandidates.min(count: 20, sortedBy: {$0.value > $1.value})
        }
        let bestFiveSentenceCandidates: [Candidate]''')
folder = source / "Sources/VimeCore/Candidates/Engine"
engine = folder / "JapaneseCandidateEngine.swift"
edit(engine, 'var currentPool:', 'var studyPool: [CandidateSnapshot] = []\n    var currentPool:')
edit(engine, 'let (result, requestOptions) = baseConversion',
     'converter.studySentences = []\n        let (result, requestOptions) = baseConversion')
edit(engine, 'let scripts =', '''studyPool = converter.studySentences.enumerated().map {
            builder.snapshot($0.element, source: .conversion, engineRank: $0.offset)
        }
        let scripts =''')
edit(folder / "JapaneseCandidateWorker.swift", 'private nonisolated static func rerankWithV6',
     'nonisolated static func rerankWithV6')
shutil.copyfile(tools / "JapaneseStudy.swift", source / "Tests/VimeCoreTests/JapaneseStudy.swift")
