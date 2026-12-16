"""Check compile paths, maps, linked libraries, dependency graphs and the C interface."""
import json
from pathlib import Path
import re
import subprocess
import sys

APPLE = sys.platform == "darwin"
LEGACY = re.compile(r"librime|vimerime|azookey|kanakanjiconverter|rimedata\.bundle|\.table\.bin|"
                    r"(?<!\w)-lrime\b|\b_?rime_(?:get_api|create_session|process_key)\b", re.I)


def checked(name, data):
    found = LEGACY.search(data)
    if found:
        raise ValueError(f"{name} references {found.group()}")
    return data


def exported(header, archive):
    declarations = re.sub(r"/\*.*?\*/", "", header.read_text(), flags=re.S)
    required = set(re.findall(r"\b(vime_\w+)\s*\(", declarations))
    cmd = ["nm", "-gU"] if APPLE else ["nm", "-g", "--defined-only"]
    symbols = subprocess.check_output(cmd + [archive], text=True)
    checked(archive, symbols)
    provided = set(re.findall(r"\bT\s+_?(vime_\w+)$", symbols, re.M))
    if not required or required != provided:
        raise ValueError(f"{archive}: mismatched C exports {required ^ provided}")
    return len(provided)


def audit(root):
    build = root / "build"
    targets = checked("CMake graph", (root / "targets.dot").read_text())
    checked("build log", (root / "build.log").read_text())
    units = json.loads((build / "compile_commands.json").read_text())
    for unit in units:
        if root not in Path(unit["file"]).resolve().parents:
            raise ValueError(f"External source: {unit['file']}")
    native = root / "Native"
    interface = {
        "core": exported(native / "include/vime/vime.h", build / "libvime.a"),
        "host": exported(native / "host/include/vime/host.h", build / "host/libvime-host.a"),
    }
    if (build / "model/libvime-model.a").exists():
        interface["model"] = exported(native / "model/include/vime/scorer.h", build / "model/libvime-model.a")
    binaries = {}
    for name in ("vime-replay", "vime-host-tests", "vime-dictc", "vime-user"):
        # Apple ld copies raw string literal bytes into the map, including invalid UTF-8.
        link_map = checked(name, (build / f"{name}.map").read_text(encoding="utf-8", errors="surrogateescape"))
        if name not in targets or "libvime.a" not in link_map:
            raise ValueError(f"{name}: missing target or native code")
        cmd = ["otool", "-L"] if APPLE else ["readelf", "-d"]
        dynamic = checked(name, subprocess.check_output(cmd + [build / name], text=True))
        libs = (re.findall(r"^\s+(\S+)\s+\(compatibility", dynamic, re.M) if APPLE
                else re.findall(r"NEEDED.*?\[(.+?)\]", dynamic))
        if not libs:
            raise ValueError(f"{name}: missing dynamic library list")
        binaries[name] = sorted(libs)
    if APPLE:
        swift = json.loads((root / "swift-deps.json").read_text())
        if swift["dependencies"]:
            raise ValueError("Unexpected Swift package dependencies")
    return dict(revision=(root / "revision").read_text().strip(), translation_units=len(units),
                exports=interface, dependencies=binaries)


if __name__ == "__main__":
    print(json.dumps(audit(Path(sys.argv[1]).resolve()), indent=2))
