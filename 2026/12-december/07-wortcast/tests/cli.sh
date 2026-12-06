#!/usr/bin/env bash
# End-to-end checks of the command line: every command runs on the examples,
# and bad input fails cleanly with exit code 1 and no crash.
set -euo pipefail
cd "$(dirname "$0")/.."
bin=./wortcast
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
fail=0

expect() {  # expect <code> <description> <command...>
    local want=$1 what=$2
    shift 2
    local got=0
    "$@" >"$tmp/out" 2>&1 || got=$?
    if [[ $got -ne $want ]]; then
        echo "FAIL $what (exit $got, wanted $want)"
        sed 's/^/    /' "$tmp/out" | head -5
        fail=1
    else
        echo "ok   $what"
    fi
}

r=examples/pale-ale.recipe
log=examples/pale-ale-log.csv
expect 0 "simulate"  "$bin" simulate --recipe "$r" --temp 18
expect 0 "synth"     "$bin" synth --recipe "$r" --out "$tmp/log.csv" --hours 48
expect 0 "track"     "$bin" track --recipe "$r" --log "$log"
expect 0 "forecast"  "$bin" forecast --recipe "$r" --log "$log" --runs 50 --deadline-days 9
expect 0 "plan"      "$bin" plan --recipe "$r" --log "$log" --out "$tmp/profile.csv"
expect 0 "chamber"   "$bin" chamber --recipe "$r" --profile "$tmp/profile.csv" --log "$log"
expect 0 "calibrate" "$bin" calibrate --points examples/tilt-calibration.csv
expect 0 "refract"   "$bin" refract --og 1.052 --brix 7.2
expect 2 "no command" "$bin"
expect 2 "unknown command" "$bin" brew
expect 1 "missing option" "$bin" track --recipe "$r"
expect 1 "unknown option" "$bin" track --recipe "$r" --log "$log" --rm-rf /
expect 1 "option given twice" "$bin" refract --og 1.05 --og 1.06 --brix 6
expect 1 "directory as recipe" "$bin" simulate --recipe examples
expect 1 "device as log" "$bin" track --recipe "$r" --log /dev/zero
expect 1 "nan temperature" "$bin" simulate --recipe "$r" --temp nan
expect 1 "huge run count" "$bin" forecast --recipe "$r" --log "$log" --runs 1e9
ln -s "$PWD/$r" "$tmp/link.recipe"
expect 1 "symlinked recipe" "$bin" simulate --recipe "$tmp/link.recipe"
ln -s /etc/passwd "$tmp/evil.csv"
expect 1 "writing through a symlink" "$bin" synth --recipe "$r" --out "$tmp/evil.csv"
printf 'og = 1.05\nog = 1.06\n' >"$tmp/dup.recipe"
expect 1 "duplicate recipe key" "$bin" simulate --recipe "$tmp/dup.recipe"
exit $fail
