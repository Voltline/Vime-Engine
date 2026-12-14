"""Check the actual APK, including the stripped shared library and installed word pack."""
import hashlib
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import zipfile


def sha256(stream):
    digest = hashlib.sha256()
    for chunk in iter(lambda: stream.read(1024 * 1024), b""):
        digest.update(chunk)
    return digest.hexdigest()


MODELS = ("TinyChineseV2KVBatchV4FP32KVINT8.mlmodelc/model.vimeml", "VimeChineseTokenizerV1.model",
          "TinyJapaneseV6KVBatchV4FP32KVINT8.mlmodelc/model.vimeml", "VimeJapaneseTokenizerV6.model")


def version(digests):
    if len(digests) == 1:
        return digests["native.vdict"]
    return hashlib.sha256("".join(f"{k} {v}\n" for k, v in sorted(digests.items())).encode()).hexdigest()


AUXILIARY = ("KatakanaEnglish.tsv", "PinyinFalseFriends.tsv", "LearningExclusions.bin",
             "PredictionBlocklist.bin", "PredictionBlocklistJapanese.bin", "PredictionBlocklistKorean.bin")
RADICAL = ("vime_radical.dict.yaml", "radical_pinyin.dict.yaml")


def resources(dictionary, models):
    # A pack can provide its own tables without requiring the neural models.
    # Only package files the native host consumes, never the legacy engines.
    sources = {"native.vdict": dictionary}
    if models:
        sources.update({name: models / name for name in MODELS})
    for root in (dictionary.parent, models):
        if root is None:
            continue
        for name in AUXILIARY:
            if (root / name).is_file():
                sources.setdefault(name, root / name)
        for name in RADICAL:
            if (root / name).is_file():
                sources.setdefault(RADICAL[0], root / name)
                break
    return sources


def prepare(assets, dictionary, models=None):
    sources = resources(dictionary, models)
    digests = {}
    for name, src in sources.items():
        dst = assets / name
        dst.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(src, dst)
        with dst.open("rb") as f:
            digests[name] = sha256(f)
    (assets / "VERSION").write_text(version(digests) + "\n")


def verify(apk, declaration, dictionary, models=None):
    ndk = Path(os.environ["ANDROID_NDK_HOME"])
    reader, = ndk.glob("toolchains/llvm/prebuilt/*/bin/llvm-readelf")
    with zipfile.ZipFile(apk) as archive, tempfile.TemporaryDirectory() as temp:
        names = archive.namelist()
        if len(names) != len(set(names)):
            raise ValueError("duplicate archive members")
        files = {name for name in names if name.startswith("assets/engine/")}
        sources = resources(dictionary, models)
        expected = {"assets/engine/VERSION"} | {"assets/engine/" + name for name in sources}
        if files != expected:
            raise ValueError(f"engine asset mismatch: {files ^ expected}")
        digests = {}
        for name, src in sources.items():
            with archive.open("assets/engine/" + name) as stream, src.open("rb") as original:
                digests[name] = sha256(stream)
                if digests[name] != sha256(original):
                    raise ValueError("engine resource mismatch: " + name)
        if version(digests) != archive.read("assets/engine/VERSION").decode().strip():
            raise ValueError("engine version does not match resource digests")
        for name in names:
            if name.startswith("lib/") and re.search("rime|azookey|swift|kanakanji", name, re.I):
                raise ValueError(f"legacy library {name}")
        library = archive.extract("lib/arm64-v8a/libVimeEngine.so", temp)
        output = subprocess.check_output([reader, "-d", "--dyn-syms", "--wide", library], text=True)
        dependencies = set(re.findall(r"NEEDED.*?\[(.+?)\]", output))
        allowed = {"libc.so", "libm.so", "libc++_shared.so", "libdl.so", "liblog.so", "libandroid.so"}
        if not dependencies or dependencies - allowed:
            raise ValueError(f"unexpected engine dependencies: {dependencies}")
        required = set(re.findall(r"external\s+fun\s+(\w+)\(", declaration.read_text()))
        methods = set(re.findall(r"\bJava_com_voltline_vime_engine_NativeEngine_(\w+)", output))
        if not required or required != methods:
            raise ValueError(f"JNI mismatch: {required ^ methods}")
        print(f"APK verified: {len(digests)} resources, {digests['native.vdict']}, {len(required)} JNI methods, {sorted(dependencies)}")


if __name__ == "__main__":
    if sys.argv[1] == "--prepare":
        prepare(*map(Path, sys.argv[2:]))
    else:
        verify(*map(Path, sys.argv[1:]))
