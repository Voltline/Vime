#!/usr/bin/env python3
"""Check the project and SwiftPM lock against the engine revision used by resource tools."""
import argparse
import json
from pathlib import Path
import re
import subprocess

ROOT = Path(__file__).resolve().parents[1]
PROJECT = ROOT / "Vime.xcodeproj"
PIN = ROOT / "Packages/VimeEngine.revision"
PBX = PROJECT / "project.pbxproj"
LOCK = PROJECT / "project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
URL = "https://github.com/Voltline/Vime-Engine.git"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--update", metavar="COMMIT", help="pin a published 40-character Git revision")
    parser.add_argument("--derived-data", type=Path, help="reuse a chosen Xcode package cache")
    args = parser.parse_args()
    rev = args.update if args.update is not None else PIN.read_text().strip()
    if not re.fullmatch("[0-9a-f]{40}", rev):
        parser.error("expected a full Git revision")
    source = PBX.read_text()
    pattern = r'(repositoryURL = "' + re.escape(URL) + r'";\s*requirement = \{\s*kind = revision;\s*revision = )([a-f0-9]{40});'
    matches = re.findall(pattern, source)
    if len(matches) != 1:
        parser.error("expected a single remote Vime-Engine package reference")
    def verify_lock():
        pins = [p for p in json.loads(LOCK.read_text())["pins"] if p["identity"] == "vime-engine"]
        if len(pins) != 1 or pins[0]["location"] != URL or pins[0]["state"].get("revision") != rev:
            parser.error("resolve the remote Vime-Engine package in Xcode and check Package.resolved")

    if args.update:
        previous = {p: p.read_bytes() for p in (PBX, PIN, LOCK)}
        cmd = ["xcodebuild", "-resolvePackageDependencies", "-project", str(PROJECT), "-scheme", "Vime"]
        if args.derived_data:
            cmd.extend(["-derivedDataPath", str(args.derived_data.resolve())])
        try:
            PBX.write_text(re.sub(pattern, lambda m: m[1] + rev + ";", source))
            PIN.write_text(rev + "\n")
            subprocess.run(cmd, cwd=ROOT, check=True)
            verify_lock()
        except BaseException:
            for path, data in previous.items():
                path.write_bytes(data)
            raise
    else:
        if matches[0][1] != rev:
            parser.error("Vime.xcodeproj does not match VimeEngine.revision")
        verify_lock()
    print("Vime-Engine", rev)


if __name__ == "__main__":
    main()
