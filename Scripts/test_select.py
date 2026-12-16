#!/usr/bin/env python3
"""Pick unit test classes for Scripts/test.sh and estimate how long they take.

    test_select.py related [--base REF]     classes related to the changed files
    test_select.py module NAME[,NAME...]    classes of one or more modules
    test_select.py all                      every class
    test_select.py skip                     classes every run leaves out unless named
    test_select.py estimate [--full] CLASS...  estimated seconds, class count, timed count ("all" = every class)
    test_select.py record LOG               store per-class durations from an xcodebuild log

`related`, `module` and `all` print one class per line on stdout and notes on
stderr. Durations come from earlier runs on this Mac (TIMINGS below); classes
never timed count as DEFAULT_SECONDS.
"""
import json
import os
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
TESTS = ROOT / "Tests/UIKit"
TIMINGS = Path(os.environ.get("VIME_TEST_TIMINGS") or
               Path.home() / "Library/Developer/Xcode/DerivedData/Vime-tests/Results/test-timings.json")
DEFAULT_SECONDS = 5.0
# Build and simulator start before the first test, warm incremental build.
OVERHEAD_SECONDS = 90
# Never run unless named: TipJarTests opens real App Store dialogs; the local,
# uncommitted eval and trace classes (Local*, ZZ*) need their own environment.
EXCLUDED = {"TipJarTests"}
LOCAL_ONLY = re.compile(r"^(Local|ZZ)")


def excluded(name):
    return name in EXCLUDED or bool(LOCAL_ONLY.match(name))

MODULES = {
    "zh": ["Chinese"],
    "ja": ["Input", "Candidates"],
    "ko": ["Korean"],
    "keyboard": ["UI"],
    "app": ["App"],
    "models": ["Models"],
    "diagnostics": ["Diagnostics"],
    "regression": ["Regression"],
}
# Source folders whose tests live in a folder of another name.
SOURCE_MODULE = {
    "Shared/Chinese": "zh", "Shared/Korean": "ko", "Shared/Input": "ja", "Shared/Candidates": "ja",
    "Shared/UI": "keyboard", "Shared/Host": "keyboard", "Shared/Preferences": "keyboard",
    "Shared/Models": "models", "Shared/Diagnostics": "diagnostics", "Keyboard": "keyboard", "Vime": "app",
    "Packages/VimeEngine/Dependencies/VimeRime": "zh", "Shared/Resources/RimeData.bundle": "zh",
}
# The core keeps the same module layout as the platform-specific sources.
SOURCE_MODULE.update({
    path.replace("Shared/", "Packages/VimeEngine/Sources/VimeCore/"): module
    for path, module in SOURCE_MODULE.items() if path.startswith("Shared/") and not path.startswith("Shared/Resources/")
})
SOURCE_MODULE["Packages/VimeEngine/Dependencies/VimeSentencePiece"] = "models"
# Changes here need no unit tests.
NO_TESTS = re.compile(r"^(Docs/|site/|\.github/|Artifacts/|Scripts/|ci_scripts/|Tests/ExtensionUI/)|\.md$|"
                      r"^Shared/Resources/Localizable\.xcstrings$|^(LICENSE|CONTRIBUTING)")
CLASS = re.compile(r"^\s*(?:@\w+\s+)*(?:final\s+)?class\s+(\w+)\s*:\s*XCTestCase", re.M)


def classes_in(path):
    return CLASS.findall(path.read_text(errors="ignore"))


def test_files():
    return sorted(TESTS.glob("*/*.swift"))


def module_classes(name):
    if name not in MODULES:
        sys.exit(f"unknown module {name}; known: {', '.join(MODULES)}")
    return [c for folder in MODULES[name] for f in sorted((TESTS / folder).glob("*.swift")) for c in classes_in(f)]


def git(*args):
    return subprocess.run(["git", *args], cwd=ROOT, capture_output=True, text=True).stdout.split("\n")


def changed_files(base):
    if base is None:
        for ref in ("origin/dev", "dev"):
            if git("rev-parse", "--verify", "-q", ref)[0]:
                base = ref
                break
    files = set()
    if base:
        merge_base = git("merge-base", "HEAD", base)[0]
        if merge_base:
            files.update(git("diff", "--name-only", merge_base))
    files.update(git("diff", "--name-only", "HEAD"))
    files.update(git("ls-files", "--others", "--exclude-standard"))
    # Include work in the sibling repository even before its revision is pinned.
    engine = ROOT.parent / "Vime-Engine"
    pin = ROOT / "Packages/VimeEngine.revision"
    if (engine / ".git").exists() and pin.is_file():
        revision = pin.read_text().strip()
        for args in (("diff", "--name-only", revision), ("ls-files", "--others", "--exclude-standard")):
            result = subprocess.run(["git", *args], cwd=engine, capture_output=True, text=True, check=True)
            files.update("Packages/VimeEngine/" + name for name in result.stdout.splitlines())
    return sorted(f for f in files if f), base


def related(base):
    files, base = changed_files(base)
    note = lambda text: print(text, file=sys.stderr)
    note(f"changed since {base or 'HEAD'}: {len(files)} files")
    sources = {f: f.read_text(errors="ignore") for f in test_files()}
    picked, modules = [], []
    def add(names):
        for name in names:
            if name not in picked:
                picked.append(name)
    for path in files:
        if path in ("Packages/VimeEngine.revision", "Packages/VimeEngine/Package.swift"):
            add(c for f in test_files() for c in classes_in(f) if not excluded(c))
            continue
        p = ROOT / path
        if NO_TESTS.search(path):
            continue
        if path.startswith("Tests/UIKit/") and path.endswith(".swift"):
            found = classes_in(p) if p.exists() else []
            if found:
                add(found)
            else:  # Support code: every test may use it.
                note(f"  {path}: shared test support; consider --all")
            continue
        stem = Path(path).stem
        if path.endswith(".swift") and len(stem) > 3:
            word = re.compile(rf"\b{re.escape(stem)}\b")
            hits = [c for f, text in sources.items() if word.search(text) for c in classes_in(f)]
            if hits:
                add(hits)
                continue
        prefix = next((k for k in sorted(SOURCE_MODULE, key=len, reverse=True) if path.startswith(k + "/") or path == k), None)
        if prefix:
            if SOURCE_MODULE[prefix] not in modules:
                modules.append(SOURCE_MODULE[prefix])
                note(f"  {path}: no test names it; whole module {SOURCE_MODULE[prefix]}")
            continue
        note(f"  {path}: no related tests known")
    for name in modules:
        add(module_classes(name))
    return picked


def load_timings():
    try:
        return json.loads(TIMINGS.read_text())
    except (OSError, ValueError):
        return {}


def slow_tests():
    """Class/test keys of tests that start with skipSlowTestUnlessFullRun()."""
    slow = set()
    for f in test_files():
        text = f.read_text(errors="ignore")
        owner = None
        for line in text.split("\n"):
            m = CLASS.match(line)
            if m:
                owner = m[1]
            m = re.match(r"\s*(?:@\w+\s+)*func\s+(test\w+)\s*\(", line)
            if m:
                current = m[1]
            elif "skipSlowTestUnlessFullRun()" in line and owner and "func skipSlow" not in line:
                slow.add(f"{owner}/{current}")
    return slow


def estimate(classes, full):
    """Seconds for these classes: tests timed before count their last time,
    slow tests count only with --full, untimed classes DEFAULT_SECONDS."""
    timings = load_timings()
    slow = set() if full else slow_tests()
    if classes == ["all"]:
        classes = [c for f in test_files() for c in classes_in(f)]
    by_class = {}
    for key, entry in timings.items():
        name = key.split("/")[0]
        if key in slow:
            continue
        by_class[name] = by_class.get(name, 0) + entry.get("seconds", 0)
    known = [c for c in classes if any(k.startswith(c + "/") for k in timings)]
    seconds = OVERHEAD_SECONDS + sum(by_class.get(c, 0) for c in known) + DEFAULT_SECONDS * (len(classes) - len(known))
    print(f"{round(seconds)} {len(classes)} {len(known)}")


def record(log):
    """Per-test durations from an xcodebuild log. A skipped test keeps the
    time of its last real run."""
    timings = load_timings()
    pattern = re.compile(r"^Test Case '-\[\w+\.(\w+) (\w+)\]' (passed|failed|skipped) \(([\d.]+) seconds\)")
    for line in open(log, errors="ignore"):
        m = pattern.match(line)
        if not m:
            continue
        key, result, seconds = f"{m[1]}/{m[2]}", m[3], float(m[4])
        entry = timings.get(key, {})
        if result == "skipped":
            entry.setdefault("seconds", 0)
        else:
            entry["seconds"] = round(seconds, 2)
        timings[key] = entry
    TIMINGS.parent.mkdir(parents=True, exist_ok=True)
    TIMINGS.write_text(json.dumps(timings, indent=0, sort_keys=True))


def main():
    args = sys.argv[1:]
    if not args:
        sys.exit(__doc__)
    command, rest = args[0], args[1:]
    if command == "related":
        base = rest[rest.index("--base") + 1] if "--base" in rest else None
        out = related(base)
    elif command == "module":
        out = [c for name in ",".join(rest).split(",") if name for c in module_classes(name)]
    elif command in ("all", "skip"):
        out = [c for f in test_files() for c in classes_in(f)]
    elif command == "estimate":
        full = "--full" in rest
        return estimate([c for c in rest if c != "--full"], full)
    elif command == "record":
        return record(rest[0])
    else:
        sys.exit(__doc__)
    if command == "skip":
        out = [c for f in test_files() for c in classes_in(f) if excluded(c)]
        for name in out:
            print(name)
        return
    for name in out:
        if not excluded(name):
            print(name)


if __name__ == "__main__":
    main()
