#!/usr/bin/env bash
set -eu

sim_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
rom="$(realpath "${1:-$sim_dir/../releases/boot0.rom}")"
results="${2:-$sim_dir/../scratch/boot-baseline}"
mkdir -p "$results"
results="$(realpath "$results")"
frames="${FRAMES:-11}"
limit="${WALL_LIMIT:-90s}"
sim="$(realpath "${SIM_EXE:-$sim_dir/obj_dir/Vemu}")"

test -x "$sim"
test -r "$rom"
sha256sum "$rom" > "$results/rom.sha256"

check_model() {
    local model="$1" work status=0
    shift
    work="$(mktemp -d "$sim_dir/../.boot-$model.XXXXXX")"
    (
        cd "$work"
        timeout "$limit" "$sim" --headless --heartbeat --rom "$rom" \
            --ram 8 --stop-at-frame "$frames" "$@"
    ) > "$results/$model.log" 2>&1 || status=$?
    if [ -f "$work/cpu_trace.log" ]; then
        mv "$work/cpu_trace.log" "$results/$model.trace"
    else
        if [ "$status" -eq 0 ]; then status=1; fi
    fi
    rmdir "$work" || status=1
    if [ "$status" -eq 0 ]; then
        grep -q "^Reached stop frame $frames" "$results/$model.log" &&
        awk '/^\[F[0-9]+\] 408[0-9A-F]+:/ { count++ } END { exit count < 100 }' \
            "$results/$model.trace" || status=1
    fi
    printf '%s\n' "$status" > "$results/$model.exit"
    printf '%s exit %s\n' "$model" "$status"
    return "$status"
}

check_model iivi & iivi=$!
check_model p600 +p600 & p600=$!
status=0
wait "$iivi" || status=1
wait "$p600" || status=1
exit "$status"
