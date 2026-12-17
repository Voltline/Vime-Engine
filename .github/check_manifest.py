"""Ensure SwiftPM's remote targets match the standalone build manifests."""
import json
from pathlib import Path
import subprocess


def manifest(path):
    return json.loads(subprocess.check_output(["swift", "package", "--package-path", path, "dump-package"]))


def main():
    root = Path(__file__).resolve().parents[1]
    package = manifest(root)
    targets = {t["name"]: t for t in package["targets"]}
    for path in ["Dependencies/VimeRime", "Dependencies/VimeSentencePiece", "AndroidSupport"]:
        standalone = manifest(root / path)
        if standalone["cxxLanguageStandard"] != package["cxxLanguageStandard"]:
            raise SystemExit(f"{path}: different C++ standard")
        for target in standalone["targets"]:
            if target["type"] != "regular":
                continue
            name = target["name"]
            target["path"] = path + "/" + (target.get("path") or f"Sources/{name}")
            if target != targets.get(name):
                raise SystemExit(f"Synchronize {path}/Package.swift and Package.swift for {name}")
            print(f"Verified {name}")


if __name__ == "__main__":
    main()
