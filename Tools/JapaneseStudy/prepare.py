"""Export HEAD into a disposable engine copy with the study tests. Run from an empty temporary directory."""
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

# git archive leaves submodules empty: clone azooKey's dictionaries from the checkout.
dictionaries = Path("Dependencies/AzooKey/Sources/KanaKanjiConverterModuleWithDefaultDictionary")
for name in ["azooKey_dictionary_storage", "azooKey_emoji_dictionary_storage"]:
    found = repo / dictionaries / name
    if not any(found.iterdir()):
        raise SystemExit(f"Run git submodule update --init --recursive first ({name} is empty)")
    target = source / dictionaries / name
    target.rmdir()
    subprocess.run(["cp", "-cR", found, target], check=True)

# The engine keeps azooKey's whole sentences itself (Dependencies/AzooKey/UPSTREAM.md);
# the study only adds its tests.
shutil.copyfile(tools / "JapaneseStudy.swift", source / "Tests/VimeCoreTests/JapaneseStudy.swift")
