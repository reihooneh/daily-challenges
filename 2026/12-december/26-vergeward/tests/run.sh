#!/usr/bin/env bash
# Vergeward test suite: numerical self-tests, end-to-end runs, hostile inputs and a fuzzer.
# Usage: tests/run.sh [--quick]
set -uo pipefail

here="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
root="$(dirname -- "$here")"
vw="$root/bin/vergeward"
ex="$root/examples/ridge-creek-road.txt"
work="$(mktemp -d)"
trap 'rm -rf -- "$work"' EXIT
quick=0; [[ "${1:-}" == "--quick" ]] && quick=1

pass=0; fail=0
ok() { pass=$((pass + 1)); printf '  ok    %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf '  FAIL  %s\n' "$1"; }
check() { if eval "$2"; then ok "$1"; else bad "$1"; fi; }

# Expect a clean refusal: exit 2 and our own error message (never an awk crash).
refuse() {
    local name="$1"; shift
    local err rc
    err="$("$@" 2>&1 >/dev/null)"; rc=$?
    if [[ $rc -eq 2 && "$err" == vergeward:\ error:* ]]; then ok "refuses: $name"
    else bad "refuses: $name (exit $rc: ${err:0:120})"; fi
}

# A copy of the example with one line replaced (sed-free, so test data stay literal).
mutate_line() {  # file pattern replacement out
    awk -v pat="$2" -v rep="$3" 'index($0, pat) == 1 && !done { print rep; done = 1; next } { print }' "$1" > "$4"
}

echo "1. Numerical self-tests (closed forms, dense references, Monte Carlo, brute force)"
out="$("$vw" selftest)"; rc=$?
echo "$out" | sed 's/^/  /' | grep -E 'FAIL|passed'
check "all self-tests pass" "[[ $rc -eq 0 ]]"

echo "2. End-to-end on the example road"
"$vw" check "$ex" > "$work/check.txt"; check "check accepts the example" "grep -q 'OK: the study file is valid' '$work/check.txt'"
"$vw" plan "$ex" --samples 200 > "$work/plan1.txt"; rc=$?
check "plan runs" "[[ $rc -eq 0 ]]"
"$vw" plan "$ex" --samples 200 > "$work/plan2.txt"
check "same seed gives the same output" "cmp -s '$work/plan1.txt' '$work/plan2.txt'"
"$vw" plan "$ex" --samples 200 --seed 99 > "$work/plan3.txt"
check "another seed gives a different posterior sample" "! cmp -s '$work/plan1.txt' '$work/plan3.txt'"
cost=$(awk '/^  Total:/ { for (i = 1; i <= NF; i++) if ($i ~ /^\$/) { gsub(/[$,;]/, "", $i); print $i; exit } }' "$work/plan1.txt")
check "plan stays within the budget" "[[ -n '$cost' ]] && (( cost <= 1500000 ))"
check "frontier never goes down as the budget grows" "awk '/^ +\\\$[0-9,]+ +[0-9.]+/ { v = \$2 + 0; if (v < last - 1e-9) bad = 1; last = v } END { exit bad }' '$work/plan1.txt'"
check "Vergeward beats hotspot practice on the example" "awk '/^  Vergeward/ { v = \$(NF-2) } /^  Hotspot practice/ { h = \$(NF-2) } END { exit !(v > h) }' '$work/plan1.txt'"
"$vw" plan "$ex" --samples 60 --budget 0 > "$work/zero.txt"
check "a zero budget builds nothing" "grep -q 'Total: 0.0 km, \\\$0' '$work/zero.txt'"
"$vw" rates "$ex" --samples 100 > "$work/rates.txt"
check "rates report the total with an interval" "grep -q 'Whole road: [0-9]* (90% interval' '$work/rates.txt'"
"$vw" report "$ex" --samples 100 --draws 4 -o "$work/r.html" > /dev/null
check "report is written" "[[ -s '$work/r.html' ]]"
check "report has no scripts and no inline style attributes" "! grep -qiE '<script|style=\"| on[a-z]+=\"|https?://' '$work/r.html'"
want=$(awk 'BEGIN{RS="</style>"} NR==1 { sub(/.*<style>/, ""); printf "%s", $0 }' "$work/r.html" | openssl dgst -sha256 -binary | base64)
check "the CSP hash matches the stylesheet" "grep -q \"sha256-$want\" '$work/r.html'"
check "the report escapes the road name" "grep -q 'Ridge Creek Road (synthetic)' '$work/r.html'"

echo "3. Hostile and broken inputs"
refuse "missing file" "$vw" check "$work/nope.txt"
refuse "a directory" "$vw" check "$work"
refuse "a device" "$vw" check /dev/zero
ln -s "$ex" "$work/link.txt"; refuse "a symbolic link" "$vw" check "$work/link.txt"
refuse "a name starting with -" "$vw" check -- -x
refuse "an unknown option" "$vw" check --evil "$ex"
refuse "an unknown command" "$vw" 'rm -rf /'
# shellcheck disable=SC2016  # the $( ) must stay literal: it is the attack being tested
refuse "shell metacharacters in a file name" "$vw" check '$(touch pwned).txt'
check "and nothing was executed" "[[ ! -e pwned ]] && [[ ! -e '$work/pwned' ]]"
head -c 6000000 /dev/zero | tr '\0' 'a' > "$work/big.txt"; refuse "a file over 5 MB" "$vw" check "$work/big.txt"
printf '[study]\nname = a\0b\n' > "$work/nul.txt"; refuse "NUL bytes" "$vw" check "$work/nul.txt"
{ echo "[study]"; printf 'name = %01200d\n' 0; } > "$work/long.txt"; refuse "a 1200-character line" "$vw" check "$work/long.txt"
printf '[evil]\n' > "$work/sec.txt"; refuse "an unknown section" "$vw" check "$work/sec.txt"
mutate_line "$ex" "budget =" "budget = 1e999" "$work/b1.txt"; refuse "an overflowing number" "$vw" check "$work/b1.txt"
mutate_line "$ex" "budget =" "budget = nan" "$work/b2.txt"; refuse "nan" "$vw" check "$work/b2.txt"
mutate_line "$ex" "budget =" "budget = 0x10" "$work/b3.txt"; refuse "a hex number" "$vw" check "$work/b3.txt"
mutate_line "$ex" "fence_effect =" "fence_effect = 1.5" "$work/b4.txt"; refuse "a share above 1" "$vw" check "$work/b4.txt"
mutate_line "$ex" "name =" "name = <script>alert(1)</script>" "$work/b5.txt"; refuse "markup in the road name" "$vw" check "$work/b5.txt"
mutate_line "$ex" "cell_m =" "system = 1" "$work/b6.txt"; refuse "an unknown key" "$vw" check "$work/b6.txt"
mutate_line "$ex" "0.0 " "0.5 1.9 8803 100 0.18 0.32" "$work/b7.txt"; refuse "segments not starting at 0" "$vw" check "$work/b7.txt"
mutate_line "$ex" "0.0 " "0.0 1.9 -5 100 0.18 0.32" "$work/b8.txt"; refuse "negative traffic" "$vw" check "$work/b8.txt"
{ cat "$ex"; echo "5 3.33"; } > "$work/b9.txt"; refuse "a carcass found on no survey" "$vw" check "$work/b9.txt"
mutate_line "$ex" "cell_m =" "cell_m = 20" "$work/b10.txt"
{ sed -n '1,/^\[segments\]/p' "$work/b10.txt"; echo "0 50 1000 80 0.5 0.5"; } > "$work/b11.txt"
refuse "a road of more than 2000 cells" "$vw" check "$work/b11.txt"
mutate_line "$ex" "budget_step =" "budget_step = 1" "$work/b12.txt"; refuse "a plan search that is too large" "$vw" plan "$work/b12.txt" --samples 50
refuse "too few samples" "$vw" rates "$ex" --samples 3
refuse "a non-numeric seed" "$vw" plan "$ex" --seed abc
refuse "a report not ending in .html" "$vw" report "$ex" -o "$work/r.txt"
refuse "a report in a missing folder" "$vw" report "$ex" -o "$work/no/such/r.html"
ln -s "$work/target.html" "$work/out.html"; refuse "a report through a symbolic link" "$vw" report "$ex" -o "$work/out.html"
check "the link target was not created" "[[ ! -e '$work/target.html' ]]"

echo "4. Fuzzing: mutated study files must be accepted or refused cleanly, never crash"
n=$(( quick ? 60 : 300 )); crashes=0
for ((i = 1; i <= n; i++)); do
    awk -v seed="$i" 'BEGIN { srand(seed) } { L[NR] = $0 } END {
        m = 1 + int(rand() * 4)
        for (k = 0; k < m; k++) {
            j = 1 + int(rand() * NR); r = rand()
            if (r < 0.25) L[j] = ""
            else if (r < 0.45) L[j] = L[1 + int(rand() * NR)]
            else if (r < 0.65) { p = 1 + int(rand() * (length(L[j]) + 1)); L[j] = substr(L[j], 1, p - 1) substr("-.e9x[]=#0 ", 1 + int(rand() * 11), 1) substr(L[j], p) }
            else if (r < 0.8) { n2 = split(L[j], f, " "); if (n2) { f[1 + int(rand() * n2)] = (rand() < 0.5 ? "-1" : "99999999"); s = f[1]; for (q = 2; q <= n2; q++) s = s " " f[q]; L[j] = s } }
            else L[j] = L[j] " " L[j]
        }
        for (j = 1; j <= NR; j++) print L[j] }' "$ex" > "$work/fz.txt"
    err="$("$vw" check "$work/fz.txt" 2>&1 >/dev/null)"; rc=$?
    if ! { [[ $rc -eq 0 ]] || [[ $rc -eq 2 && "$err" == vergeward:\ error:* ]]; }; then
        crashes=$((crashes + 1)); cp "$work/fz.txt" "$work/crash-$i.txt"; echo "    crash on mutation $i: rc $rc ${err:0:100}"
    fi
    if (( i % 30 == 0 )) && [[ $rc -eq 0 ]]; then
        err="$("$vw" plan "$work/fz.txt" --samples 50 2>&1 >/dev/null)"; rc=$?
        if ! { [[ $rc -eq 0 ]] || [[ $rc -eq 2 && "$err" == vergeward:\ error:* ]]; }; then
            crashes=$((crashes + 1)); echo "    full-run crash on mutation $i: rc $rc ${err:0:100}"
        fi
    fi
done
check "$n mutated files: no crashes" "[[ $crashes -eq 0 ]]"

echo "5. Shell lint"
if command -v shellcheck >/dev/null 2>&1; then
    check "shellcheck is clean" "shellcheck -x '$vw' '$here/run.sh'"
else echo "  (shellcheck not installed; skipped)"; fi

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[[ $fail -eq 0 ]]
