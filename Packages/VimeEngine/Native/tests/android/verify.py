"""Check the actual APK, including the stripped shared library and installed word pack."""
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import zipfile


sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "tools"))
from host_resources import prepare, resources, sha256, version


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
        prepare(Path(sys.argv[2]), resources(*map(Path, sys.argv[3:])))
    else:
        verify(*map(Path, sys.argv[1:]))
