"""Check the actual APK, including the stripped shared library and installed word pack."""
import hashlib
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import zipfile


def sha256(stream):
    digest = hashlib.sha256()
    for chunk in iter(lambda: stream.read(1024 * 1024), b""):
        digest.update(chunk)
    return digest.hexdigest()


def verify(apk, declaration, dictionary):
    ndk = Path(os.environ["ANDROID_NDK_HOME"])
    reader, = ndk.glob("toolchains/llvm/prebuilt/*/bin/llvm-readelf")
    with zipfile.ZipFile(apk) as archive, tempfile.TemporaryDirectory() as temp:
        names = archive.namelist()
        if len(names) != len(set(names)):
            raise ValueError("duplicate archive members")
        files = {name for name in names if name.startswith("assets/engine/")}
        if files != {"assets/engine/VERSION", "assets/engine/native.vdict"}:
            raise ValueError(f"unexpected engine assets: {files}")
        with archive.open("assets/engine/native.vdict") as stream:
            digest = sha256(stream)
        with dictionary.open("rb") as stream:
            if digest != sha256(stream):
                raise ValueError("pack differs from the input")
        if digest != archive.read("assets/engine/VERSION").decode().strip():
            raise ValueError("engine version does not match dictionary digest")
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
        print(f"APK verified: {digest}, {len(required)} JNI methods, {sorted(dependencies)}")


if __name__ == "__main__":
    verify(*map(Path, sys.argv[1:]))
