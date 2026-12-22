#!/bin/bash
# Only the isolated numeric report. Never copy the app group or learning data.
set -euo pipefail
cd "$(dirname "$0")/.."
: "${VIME_DEVICE:?Set the trial phone UDID}"
. Scripts/lease.sh
trap 'lease_release_all' EXIT
lease_enabled || exit 2
lease_acquire leased --agent m8_read_counts.sh --device-kind device --ttl 5m --no-wait \
    --purpose "read M8 counters" --udid "$(lease_resolve "$VIME_DEVICE")"
case "${1:-}" in
    ""|--active) folder=M8Trial-v1 ;;
    *) echo "Usage: $0 [--active]" >&2; exit 2 ;;
esac
dest=$(mktemp -d /private/tmp/vime-m8-summary.XXXXXX)
request=$(uuidgen)
xcrun devicectl device process launch --device "$VIME_DEVICE" com.Voltline.Vime --m8-export-counts "$request"
sleep 2
xcrun devicectl device copy from --device "$VIME_DEVICE" --domain-type appGroupDataContainer \
    --domain-identifier group.com.Voltline.Vime --source "Library/Caches/$folder/$request.json" \
    --destination "$dest/counts.json"
python3 -m json.tool "$dest/counts.json"
