#!/bin/bash
# Build a separate simulator project without changing the published SwiftPM pin.
set -euo pipefail
cd "$(dirname "$0")/../.."
engine=$(cd "${1:?Pass the experimental Vime-Engine worktree}" && pwd)
shift
test -f "$engine/Sources/VimeCore/Chinese/ChineseActiveTrial.swift"
stage=$(mktemp -d /private/tmp/vime-active-ios.XXXXXX)
echo "Simulator staging directory $stage"
cp -cR Vime.xcodeproj Shared Keyboard Vime Tests Configuration Scripts Packages "$stage/"
cd "$stage"
python3 - "$engine" <<'PY'
import json, sys
from pathlib import Path
proj = Path("Vime.xcodeproj/project.pbxproj")
text = proj.read_text()
start = text.index("/* Begin XCRemoteSwiftPackageReference section */")
end = text.index("/* End XCRemoteSwiftPackageReference section */") + len("/* End XCRemoteSwiftPackageReference section */")
assert text[start:end].count("repositoryURL") == 1
section = """/* Begin XCLocalSwiftPackageReference section */
        A86000000000000000000001 = {
            isa = XCLocalSwiftPackageReference;
            relativePath = %s;
        };
/* End XCLocalSwiftPackageReference section */""" % json.dumps(sys.argv[1])
proj.write_text(text[:start] + section + text[end:])
PY
export SIMLEASE_AGENT=vime-active
export VIME_DERIVED_DATA=${VIME_DERIVED_DATA:-"$stage/DerivedData"}
if [[ $# == 0 ]]; then set -- ChineseCandidateCharacterTests/testActiveTrialSettingsAndRollback KeyboardSettingsBackupTests ChineseLearningExclusionTests RimeEngineTests; fi
bash Scripts/test.sh "$@"
