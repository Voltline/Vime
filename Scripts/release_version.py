#!/usr/bin/env python3
"""Read and advance the marketing version for the weekly release flow.

`current` prints MARKETING_VERSION. `next` compares the head ref with the
latest release tag: any feature since that tag raises the minor version,
otherwise the patch version; `--patch` always raises the patch version, for a
hotfix cut from main. A version already raised on the head ref and not yet
released is kept, so a skipped release week does not bump twice.

`branch` prints the newest release/x.y[.z] branch of a remote. `resolve`
settles merge conflicts in the project file where both sides only set
MARKETING_VERSION, keeping the higher version, so merging a hotfix branch
back into a dev that has already moved on does not stop on the version.
"""

import argparse
import re
import subprocess
import sys
from pathlib import Path

PROJECT = "Vime.xcodeproj/project.pbxproj"
SETTING = re.compile(r"(MARKETING_VERSION = )([0-9.]+)(;)")
TAG = re.compile(r"^v(\d+)\.(\d+)(?:\.(\d+))?$")
BRANCH = re.compile(r"^release/(\d+)\.(\d+)(?:\.(\d+))?$")
CONFLICT = re.compile(r"^<<<<<<< [^\n]*\n(.*?)^=======\n(.*?)^>>>>>>> [^\n]*\n", re.M | re.S)
FEATURE = re.compile(r"^(feat(\(.+\))?!?:|Merge pull request #\d+ from [^/\s]+/feat/)")


def git(*args):
    return subprocess.run(["git", *args], check=True, capture_output=True, text=True).stdout.strip()


def parse(text):
    parts = [int(part) for part in text.split(".")]
    if not 1 <= len(parts) <= 3:
        raise ValueError(f"unsupported version {text!r}")
    return tuple(parts + [0] * (3 - len(parts)))


def format_version(version):
    major, minor, patch = version
    return f"{major}.{minor}" + (f".{patch}" if patch else "")


def project_version(source):
    versions = {match.group(2) for match in SETTING.finditer(source)}
    if len(versions) != 1:
        sys.exit(f"MARKETING_VERSION differs between targets: {sorted(versions)}")
    return parse(versions.pop())


def version_at(ref):
    return project_version(git("show", f"{ref}:{PROJECT}"))


def latest_tag(ref):
    tags = [tag for tag in git("tag", "--merged", ref, "--list", "v*").splitlines() if TAG.match(tag)]
    return max(tags, key=lambda tag: parse(tag[1:]), default=None)


def next_version(base_ref, head_ref, patch_only=False):
    tag = latest_tag(base_ref)
    base = parse(tag[1:]) if tag else version_at(base_ref)
    since = tag or base_ref
    subjects = git("log", "--format=%s", f"{since}..{head_ref}").splitlines()
    current = version_at(head_ref)
    if not subjects and not patch_only:
        return current
    major, minor, patch = base
    if patch_only:
        return max(current, (major, minor, patch + 1))
    if any(FEATURE.match(subject) for subject in subjects):
        candidate = (major, minor + 1, 0)
    else:
        candidate = (major, minor, patch + 1)
    return max(current, candidate)


def release_branch(remote):
    names = [ref.removeprefix(f"{remote}/") for ref in
             git("for-each-ref", "--format=%(refname:short)", f"refs/remotes/{remote}/release/").splitlines()]
    names = [name for name in names if BRANCH.match(name)]
    return max(names, key=lambda name: parse(name.removeprefix("release/")), default=None)


def resolve_conflicts(source):
    """Return source with version-only conflicts settled, or None if others remain."""
    def settle(match):
        ours, theirs = match.group(1), match.group(2)
        if SETTING.sub("", ours) != SETTING.sub("", theirs) or not SETTING.search(ours):
            raise ValueError
        return ours if project_version(ours) >= project_version(theirs) else theirs
    try:
        return CONFLICT.sub(settle, source)
    except (ValueError, SystemExit):
        return None


def write(version):
    path = Path(PROJECT)
    path.write_text(SETTING.sub(lambda match: match.group(1) + format_version(version) + match.group(3), path.read_text()))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("current")
    upcoming = commands.add_parser("next")
    upcoming.add_argument("--base-ref", default="origin/main", help="last released branch")
    upcoming.add_argument("--head-ref", default="HEAD", help="branch being cut")
    upcoming.add_argument("--write", action="store_true", help="update the project file")
    upcoming.add_argument("--patch", action="store_true", help="raise the patch version (hotfix)")
    newest = commands.add_parser("branch")
    newest.add_argument("--remote", default="origin")
    commands.add_parser("resolve")
    arguments = parser.parse_args()

    if arguments.command == "branch":
        name = release_branch(arguments.remote)
        if not name:
            sys.exit(f"no release/x.y branch on {arguments.remote}")
        print(name)
        return
    if arguments.command == "resolve":
        path = Path(PROJECT)
        resolved = resolve_conflicts(path.read_text())
        if resolved is None:
            sys.exit(f"{PROJECT} has conflicts other than MARKETING_VERSION")
        path.write_text(resolved)
        return

    if arguments.command == "current":
        print(format_version(project_version(Path(PROJECT).read_text())))
        return
    version = next_version(arguments.base_ref, arguments.head_ref, arguments.patch)
    if arguments.write:
        write(version)
    print(format_version(version))


if __name__ == "__main__":
    main()
