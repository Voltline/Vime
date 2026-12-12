# Leases through simlease for test.sh, eval.sh and install_device.sh (sourced).
#
# Every simulator and iPhone a script drives is leased for as long as it
# runs, including ones named with VIME_SIMULATOR, VIME_DEVICE or
# VIME_EVAL_DEVICES, so two sessions never drive the same one. The purpose
# shows in `simlease list`, `simlease devices` and `simlease tui`.
#
#   lease_acquire VAR [simlease acquire options]   leases one device; its UDID goes in VAR
#   lease_resolve NAME_OR_UDID                     prints the UDID simlease knows it by
#   lease_release_all [--cooldown 20m]             releases what this script leased
#
# lease_acquire returns simlease's exit code: 3 when another session holds
# the device (or it is cooling down), 6 when a phone is locked. Without
# simlease, on CI, or with a simlease older than 0.2 (no --purpose),
# leasing is skipped: lease_enabled fails and lease_acquire leaves VAR empty.

lease_udids=()

lease_enabled() {
    [ -z "${CI:-}" ] && command -v simlease > /dev/null \
        && simlease acquire --help 2>&1 | grep -q -- --require-unlocked
}

lease_resolve() {
    simlease devices --all --json 2> /dev/null | python3 -c '
import json, sys
want = sys.argv[1].lower()
for d in json.load(sys.stdin)["devices"]:
    if want in (d["udid"].lower(), d["name"].lower()):
        print(d["udid"]); break
else:
    print(sys.argv[1])' "$1"
}

lease_acquire() {
    local var=$1; shift
    printf -v "$var" '%s' ""
    lease_enabled || return 0
    local got status=0
    got=$(simlease acquire --pid $$ "$@") || status=$?
    [ "$status" = 0 ] || return "$status"
    printf -v "$var" '%s' "$got"
    lease_udids+=("$got")
}

lease_release_all() {
    local udid
    for udid in ${lease_udids[@]+"${lease_udids[@]}"}; do
        simlease release "$udid" "$@" > /dev/null 2>&1 || true
    done
    lease_udids=()
}

# Why a lease failed, for the caller's error message.
lease_why() {
    case "$1" in
        3) echo "held by another session or cooling down (see simlease devices)" ;;
        4) echo "the simulator budget is full" ;;
        5) echo "it is protected in simlease's config" ;;
        6) echo "the phone is locked; unlock it and keep it unlocked" ;;
        *) echo "simlease exit $1" ;;
    esac
}
