#!/usr/bin/env bash
# End-to-end checks of the command line, including hostile arguments.
set -euo pipefail
cd "$(dirname "$0")/.."
BIN=./voltfair
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
pass=0
fail=0
ok() { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); echo "  FAIL: $1"; }
check() {  # check DESCRIPTION -- command...: passes when the command succeeds
  local what=$1; shift 2
  if "$@"; then ok; else bad "$what"; fi
}
expect_code() {  # expect_code CODE DESCRIPTION -- command...
  local want=$1 what=$2; shift 3
  local got=0
  "$@" >"$T/out" 2>&1 || got=$?
  if [ "$got" -eq "$want" ]; then ok; else bad "$what (exit $got, wanted $want)"; cat "$T/out"; fi
}

expect_code 0 "simulate" -- $BIN simulate --customers 8 --days 12 --seed 4 --fault M03 --fault-day 6 --out "$T/d.csv" --truth "$T/t.feeder"
expect_code 0 "topology" -- $BIN topology "$T/d.csv" --truth "$T/t.feeder"
check "topology prints the comparison" -- grep -q "parents right" "$T/out"
expect_code 0 "fit" -- $BIN fit "$T/d.csv" --out "$T/m.feeder"
expect_code 0 "envelope" -- $BIN envelope "$T/m.feeder" "$T/d.csv" --policy equal --csv "$T/lim.csv"
check "limits csv" -- grep -q "^meter,limit_kw" "$T/lim.csv"
expect_code 0 "hosting" -- $BIN hosting "$T/m.feeder" "$T/d.csv" --steps 4 --draws 100
expect_code 3 "watch raises an alarm (exit 3)" -- $BIN watch "$T/d.csv" --model "$T/m.feeder"
expect_code 0 "report" -- $BIN report "$T/d.csv" --out "$T/r.html" --draws 200
check "report has a CSP" -- grep -q "Content-Security-Policy" "$T/r.html"

# Hostile or broken input.
expect_code 2 "no command" -- $BIN
expect_code 2 "unknown command" -- $BIN frobnicate
expect_code 1 "unknown option" -- $BIN fit "$T/d.csv" --out "$T/x" --evil 1
expect_code 1 "option given twice" -- $BIN envelope "$T/m.feeder" "$T/d.csv" --eps 0.1 --eps 0.2
expect_code 1 "eps out of range" -- $BIN envelope "$T/m.feeder" "$T/d.csv" --eps 0.9
expect_code 1 "slot out of range" -- $BIN envelope "$T/m.feeder" "$T/d.csv" --slot 99
expect_code 1 "missing file" -- $BIN topology "$T/nope.csv"
expect_code 1 "directory as input" -- $BIN topology "$T"
ln -s "$T/d.csv" "$T/link.csv"
expect_code 1 "symlink input refused" -- $BIN topology "$T/link.csv"
ln -s "$T/victim" "$T/out-link.html"
expect_code 1 "symlink output refused" -- $BIN report "$T/d.csv" --out "$T/out-link.html" --draws 100
check "nothing written through the symlink" -- test ! -e "$T/victim"
printf 'interval,meter,voltage_v,p_kw,q_kvar\n0,TX,240;rm -rf /,0,0\n' >"$T/evil.csv"
expect_code 1 "shell metacharacters are just bad numbers" -- $BIN topology "$T/evil.csv"
expect_code 1 "customers out of range" -- $BIN simulate --customers 100000 --out "$T/z.csv"

echo "cli: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
