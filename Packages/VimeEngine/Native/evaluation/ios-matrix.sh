#!/bin/bash
# Run all three captures on a single leased iOS simulator.
set -euo pipefail
if [[ $# -ne 4 && $# -ne 5 ]]; then
    echo "usage: $0 simulator-replay pack.vdict resources output-directory [cases.json]" >&2
    exit 2
fi
mkdir -p "$4"
here=$(dirname "$0")
python3 -B "$here/matrix.py" --prepare "$4/matrix.tsv" --cases "${5:-$here/cases.json}"
exec simlease run --agent vime-native-matrix --device-kind sim --wait 10m \
    --purpose "Vime native dictionary and model evaluation" -- /bin/bash -eu -c '
    : "${SIMLEASE_UDID:?missing simlease lease}"
    xcrun simctl bootstatus "$SIMLEASE_UDID" -b
    capture() {
        local label=$1
        shift
        xcrun simctl spawn "$SIMLEASE_UDID" "$binary" "$dictionary" --batch "$out/matrix.tsv" "$@" > "$out/sim-$label.txt"
    }
    binary=$1
    dictionary=$2
    resources=$3
    out=$4
    capture base
    capture zh zh "$resources/TinyChineseV2KVBatchV4FP32KVINT8.mlmodelc/model.vimeml" "$resources/VimeChineseTokenizerV1.model"
    capture ja ja "$resources/TinyJapaneseV6KVBatchV4FP32KVINT8.mlmodelc/model.vimeml" "$resources/VimeJapaneseTokenizerV6.model"
' bash "$@"
