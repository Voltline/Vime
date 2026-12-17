#!/bin/sh
# Xcode Cloud: restore resources kept out of the public repository. Builds
# stop here when the VIME_RESOURCE_KEY secret is missing or wrong.
set -eu
cd "${CI_PRIMARY_REPOSITORY_PATH:-$(dirname "$0")/..}"
python3 Scripts/engine_pin.py
swift Scripts/seal_resource.swift open \
    ci_scripts/LearningExclusions.sealed Shared/Resources/LearningExclusions.bin
swift Scripts/seal_resource.swift open \
    ci_scripts/PredictionBlocklist.sealed Shared/Resources/PredictionBlocklist.bin
swift Scripts/seal_resource.swift open \
    ci_scripts/PredictionBlocklistJapanese.sealed Shared/Resources/PredictionBlocklistJapanese.bin
