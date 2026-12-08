#!/usr/bin/env bash
# ok() always succeeds, so 'test && ok || bad' below is a safe if/else.
# shellcheck disable=SC2015
# Flanchain test suite: numerical checks against reference methods, known answers, calibration,
# and hostile input.  Run from anywhere: tests/run.sh
set -uo pipefail
export LC_ALL=C

HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(cd -- "$HERE/.." && pwd)
FC="$ROOT/bin/flanchain"
EX="$ROOT/examples"
TMP=$(mktemp -d)
trap 'rm -rf -- "$TMP"' EXIT

pass=0
fail=0
ok() { pass=$((pass + 1)); printf '  ok    %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf '  FAIL  %s\n' "$1"; [[ -n ${2:-} ]] && printf '        %s\n' "$2"; }

# expect_ok NAME PATTERN CMD...: command succeeds and its output matches the (grep -E) pattern
expect_ok() {
  local name=$1 pat=$2 out
  shift 2
  if out=$("$@" 2>&1) && grep -Eq -- "$pat" <<<"$out"; then ok "$name"; else bad "$name" "$(head -c 300 <<<"$out")"; fi
}
# expect_err NAME PATTERN CMD...: command fails with exit code 2 and the message matches
expect_err() {
  local name=$1 pat=$2 out code
  shift 2
  out=$("$@" 2>&1)
  code=$?
  if ((code == 2)) && grep -Eq -- "$pat" <<<"$out"; then ok "$name"; else bad "$name" "exit $code: $(head -c 300 <<<"$out")"; fi
}
# close A B TOL: |A - B| <= TOL
close() { awk -v a="$1" -v b="$2" -v t="$3" 'BEGIN { d = a - b; if (d < 0) d = -d; exit !(d <= t) }'; }

echo 'Eigen solver'
expect_ok 'Lanczos matches Jacobi on 20 random graphs (n=25) and the exact path-graph pair' '^PASS$' "$FC" eigcheck --n 25 --reps 20
expect_ok 'Lanczos matches Jacobi at n=70 and the path graph' '^PASS$' "$FC" eigcheck --n 70 --reps 2 --seed 11
expect_ok 'a 600-die path graph (restarts + envelope inverse iteration) to 1e-8' '^PASS$' "$FC" eigcheck --n 600

echo 'Estimators against hand-worked values'
# obverse dies seen on 1,1,1,1,2,4 coins: n=10, d=6, f1=4, f2=1
cat >"$TMP/toy.txt" <<'EOF'
c1 A R1
c2 B R1
c3 C R1
c4 D R1
c5 E R1
c6 E R1
c7 F R1
c8 F R1
c9 F R1
c10 F R1
EOF
out=$("$FC" estimate "$TMP/toy.txt")
row() { awk -v e="$1" '$1 == e { print $2; exit }' <<<"$out"; }
# Carter: n/d < 2 -> nd / (1.214n - 1.197d) = 60 / 4.958
close "$(row carter)" 12.1 0.05 && ok 'Carter formula, n/d < 2 branch' || bad 'Carter formula' "$(row carter)"
close "$(row coverage)" 10.0 0.01 && ok 'Good-Turing coverage estimate d / (1 - f1/n) = 10' || bad 'coverage estimate' "$(row coverage)"
# Chao1 bias-corrected: 6 + (9/10) * 4*3 / (2*2) = 8.7
close "$(row chao1)" 8.7 0.01 && ok 'Chao1 bias-corrected = 8.7' || bad 'Chao1' "$(row chao1)"
# occupancy MLE by direct evaluation of the likelihood at every D (independent of the O(1) walk)
ref=$(awk 'BEGIN { n = 10; d = 6; best = -1e300
  for (D = d; D <= 2000; D++) { l = 0; for (i = 0; i < d; i++) l += log(D - i); l -= n * log(D); if (l > best) { best = l; bd = D } }
  print bd }')
close "$(row occupancy)" "$ref" 0.01 && ok "occupancy MLE equals brute-force likelihood maximum ($ref)" || bad 'occupancy MLE' "$(row occupancy) vs $ref"
grep -q 'sample coverage 60%' <<<"$out" && ok 'sample coverage 1 - f1/n = 60%' || bad 'sample coverage'
# all singletons: nothing can bound the total
for i in 1 2 3 4 5; do echo "s$i X$i Y$i"; done >"$TMP/single.txt"
expect_ok 'all-singleton sample reports unbounded estimates' 'coverage +inf' "$FC" estimate "$TMP/single.txt"

echo 'Estimator calibration (synthetic mints, fixed seeds)'
out=$("$FC" simulate estimate --dies 100 --coins 150 --reps 300 --seed 3)
cov=$(awk '$1 == "chao1" { sub(/%/, "", $5); print $5 }' <<<"$out")
close "$cov" 94 6 && ok "Chao1 95% interval covers the truth ${cov}% of the time (equal output)" || bad 'Chao1 coverage' "$out"
cov=$(awk '$1 == "occupancy" { sub(/%/, "", $5); print $5 }' <<<"$out")
close "$cov" 95 5 && ok "occupancy interval covers ${cov}% when its model holds" || bad 'occupancy coverage' "$out"
bias=$(awk '$1 == "occupancy" { sub(/%/, "", $3); print $3 }' <<<"$out")
close "$bias" 0 3 && ok "occupancy estimate unbiased when its model holds (${bias}%)" || bad 'occupancy bias' "$out"
out=$("$FC" simulate estimate --dies 100 --coins 150 --shape 1 --reps 300 --seed 3)
cov=$(awk '$1 == "occupancy" { sub(/%/, "", $5); print $5 }' <<<"$out")
awk -v c="$cov" 'BEGIN { exit !(c < 60) }' && ok "occupancy interval undercovers (${cov}%) when die output is unequal, as it should" || bad 'occupancy under heterogeneity' "$out"

echo 'Seriation'
# local search against exhaustive search over all orders, on random messy records
n8=0
misses=0
for s in $(seq 1 60); do
  out=$(awk -v seed="$s" -f "$ROOT/lib/common.awk" -f "$HERE/random_record.awk" | "$FC" seriate --exact -)
  grep -q 'missed' <<<"$out" && misses=$((misses + 1))
  n8=$((n8 + $(grep -c 'all 8!' <<<"$out")))
done
((misses == 0)) && ok "iterated local search reaches the exhaustive optimum (60 records, $n8 eight-die chains)" || bad 'local search vs exhaustive' "$misses misses"

out=$("$FC" seriate "$EX/hoard-of-veltis.txt")
# the generator's true striking order, chain by chain (it is printed by the script that made the file)
for want in 'A06 =P12= A16 =P10= A09 =P10,P29= A13 =P05= A08 =P23= A12 =P13= A02' \
  'A01 =P22= A04 =P14= A05 =P02= A03' 'A14 =P26= A10 =P28= A15 =P28= A07'; do
  grep -qF "links: $want" <<<"$out" && ok "example hoard: recovers the true order and direction ${want%% *}..." || bad "example order $want"
done
grep -q 'heaviest first: 3 1 2' <<<"$out" && ok 'example hoard: weight trend puts the chains in their true order' || bad 'weight order'

# line order of the record must not change the answer
first=$(grep 'links:' <<<"$out" | sort)
for s in 1 2 3; do
  again=$(grep -v '^#' "$EX/hoard-of-veltis.txt" | awk -v s="$s" 'BEGIN { srand(s) } { print rand() "\t" $0 }' | sort | cut -f2- | "$FC" seriate - | grep 'links:' | sort)
  [[ $again == "$first" ]] && ok "shuffled record ($s) gives the same chains" || bad "shuffle $s"
done

# a perfect consecutive-ones staircase scrambled: must come back with no holes
for i in 1 2 3 4 5 6 7 8 9 10 11 12; do
  printf 'a%d O%02d R%02d\nb%d O%02d R%02d\n' "$i" "$i" "$i" "$i" "$i" $((i + 1))
done | awk 'BEGIN { srand(5) } { print rand() "\t" $0 }' | sort | cut -f2- >"$TMP/stair.txt"
out=$("$FC" seriate "$TMP/stair.txt")
grep -q 'holes 0' <<<"$out" && grep -Eq 'links: O(01|12) =R..= O(02|11) ' <<<"$out" && ok 'scrambled 12-die staircase is put back in order' || bad 'staircase' "$(grep links <<<"$out")"

out=$("$FC" simulate seriate --obverse 25 --coins 400 --stray 0.02 --reps 6 --seed 4)
tau=$(awk '/iterated/ { print $6 }' <<<"$out")
spec=$(awk '/spectral order only/ { print $5 }' <<<"$out")
awk -v t="$tau" 'BEGIN { exit !(t >= 0.95) }' && ok "synthetic mints: order recovered with Kendall tau $tau" || bad 'sim tau' "$out"
awk -v t="$tau" -v s="$spec" 'BEGIN { exit !(t >= s) }' && ok "search improves on the spectral order alone ($spec -> $tau)" || bad 'search vs spectral' "$out"
grep -Eq 'iterated.* 100%$' <<<"$out" && ok 'die states point every synthetic chain the right way' || bad 'direction' "$out"

a=$("$FC" seriate --boot 30 --seed 9 "$EX/hoard-of-veltis.txt")
b=$("$FC" seriate --boot 30 --seed 9 "$EX/hoard-of-veltis.txt")
[[ $a == "$b" ]] && ok 'bootstrap is reproducible from its seed' || bad 'bootstrap determinism'
grep -q 'pos  1 \[' <<<"$a" && ok 'bootstrap prints position ranges' || bad 'bootstrap ranges'

echo 'Die states'
cat >"$TMP/states.txt" <<'EOF'
k1 O1 R1
k2 O1 R1 rflaws=crack
k3 O2 R1 rflaws=crack,break
k4 O3 R2 rflaws=blob
k5 O3 R2 rflaws=chip
EOF
out=$("$FC" states "$TMP/states.txt")
grep -q 'O1       before O2' <<<"$out" && ok 'reverse-die flaw growth orders its obverse partners' || bad 'precedence' "$out"
grep -q 'CONFLICT' <<<"$out" && ok 'non-nested flaw sets on one die are flagged' || bad 'conflict' "$out"
expect_ok 'record without flaws says so' 'No die states' "$FC" states "$TMP/stair.txt"

echo 'Other commands'
expect_ok 'check summarises the example' 'Record OK: 120 coins, 16 obverse dies, 25 reverse dies' "$FC" check "$EX/hoard-of-veltis.txt"
out=$("$FC" dot "$EX/hoard-of-veltis.txt")
opens=$(tr -cd '{' <<<"$out" | wc -c)
closes=$(tr -cd '}' <<<"$out" | wc -c)
[[ $out == graph\ flanchain* && $opens == "$closes" ]] && ok 'DOT output is a balanced graph' || bad 'dot'
expect_ok 'dated example orients chains by date' 'set by dates' "$FC" seriate "$EX/dated-drachms.txt"
expect_ok '--ascii output has no bytes above 127' '^0$' bash -c "\"$FC\" seriate --ascii \"$EX/hoard-of-veltis.txt\" | LC_ALL=C grep -c \$'[\x80-\xff]' || true"
expect_ok 'standard input works' 'Record OK' bash -c "\"$FC\" check - < \"$EX/hoard-of-veltis.txt\""

echo 'Hostile and broken input'
ln -s "$EX/hoard-of-veltis.txt" "$TMP/link.txt"
expect_err 'symbolic link refused' 'regular file' "$FC" check "$TMP/link.txt"
expect_err 'directory refused' 'regular file' "$FC" check "$TMP"
expect_err 'missing file refused' 'regular file' "$FC" check "$TMP/nope.txt"
head -c 1100000 /dev/zero | tr '\0' 'a' >"$TMP/big.txt"
expect_err 'record over 1 MB refused' 'larger than 1 MB' "$FC" check "$TMP/big.txt"
printf '# only a comment\n\n' >"$TMP/empty.txt"
expect_err 'record with only comments' 'no coins' "$FC" estimate "$TMP/empty.txt"
# shellcheck disable=SC2016  # the $(...) is meant to stay literal: it is the attack
printf 'c1 O1;$(touch${IFS}%s/pwned) R1\n' "$TMP" >"$TMP/inj.txt"
expect_err 'shell syntax in a die name is rejected, never run' 'names use' "$FC" seriate "$TMP/inj.txt"
[[ ! -e $TMP/pwned ]] && ok 'nothing was executed' || bad 'injection ran'
printf 'c1 O1 R1 weight=1e9\n' >"$TMP/w.txt"
expect_err 'weight in exponent form refused' 'weight is grams' "$FC" check "$TMP/w.txt"
printf 'c1 O1 R1 weight=0\n' >"$TMP/w0.txt"
expect_err 'zero weight refused' 'weight is grams' "$FC" check "$TMP/w0.txt"
printf 'c1 O1 R1 date=99999\n' >"$TMP/d.txt"
expect_err 'date out of range refused' 'date is a whole year' "$FC" check "$TMP/d.txt"
printf 'c1 O1 R1\nc1 O2 R2\n' >"$TMP/dup.txt"
expect_err 'duplicate coin refused' 'appears twice' "$FC" check "$TMP/dup.txt"
printf 'c1 O1 R1 colour=red\n' >"$TMP/key.txt"
expect_err 'unknown key refused' 'unknown key' "$FC" check "$TMP/key.txt"
printf 'c1 O1 R1 weight=17 weight=16\n' >"$TMP/key2.txt"
expect_err 'repeated key refused' 'given twice' "$FC" check "$TMP/key2.txt"
printf 'c1 O1\n' >"$TMP/short.txt"
expect_err 'missing reverse die refused' 'expected COIN OBVERSE REVERSE' "$FC" check "$TMP/short.txt"
printf 'c1 O1 R1 a=1 b=2 c=3 d=4 e=5\n' >"$TMP/long.txt"
expect_err 'too many fields refused' 'too many fields' "$FC" check "$TMP/long.txt"
printf 'c1 O1 R1 rflaws=%s\n' "$(seq -s, 1 30 | sed 's/[0-9]*/f&/g')" >"$TMP/fl.txt"
expect_err 'flaw list over 24 refused' 'flaw list holds' "$FC" check "$TMP/fl.txt"
printf 'c1 O1 R1 rflaws=a,,b\n' >"$TMP/fl2.txt"
expect_err 'empty flaw name refused' 'flaw names use' "$FC" check "$TMP/fl2.txt"
printf 'c1 O\001 R1\n' >"$TMP/ctl.txt"
expect_err 'control characters refused' 'printable' "$FC" check "$TMP/ctl.txt"
printf 'c1 %s R1\n' "$(printf 'x%.0s' $(seq 1 40))" >"$TMP/longname.txt"
expect_err 'name over 32 characters refused' 'names use' "$FC" check "$TMP/longname.txt"
printf 'c1 O1 R1\r\nc2 O1 R2\r\n' >"$TMP/crlf.txt"
expect_ok 'Windows line endings accepted' 'Record OK: 2 coins' "$FC" check "$TMP/crlf.txt"
awk 'BEGIN { for (i = 1; i <= 5001; i++) print "c" i, "O1", "R1" }' >"$TMP/many.txt"
expect_err 'more than 5000 coins refused' 'more than 5000 coins' "$FC" check "$TMP/many.txt"
awk 'BEGIN { for (i = 1; i <= 1501; i++) print "c" i, "O" i, "R1" }' >"$TMP/dies.txt"
expect_err 'more than 1500 dies refused' 'more than 1500 obverse' "$FC" check "$TMP/dies.txt"

echo 'Options'
expect_err 'unknown command' 'Usage' "$FC" frobnicate
expect_err '--boot above 1000' 'is 0 to 1000' "$FC" seriate --boot 5000 "$EX/hoard-of-veltis.txt"
expect_err '--seed 0' 'is 1 to' "$FC" seriate --seed 0 "$EX/hoard-of-veltis.txt"
expect_err '--seed not a number' 'whole number' "$FC" seriate --seed 7abc "$EX/hoard-of-veltis.txt"
expect_err '--shape in exponent form' 'number like' "$FC" simulate estimate --shape 1e3
expect_err '--life too small' 'is 0.05 to 20' "$FC" simulate seriate --life 0.01
expect_err 'oversized simulation refused' 'at most' "$FC" simulate seriate --coins 5000 --reps 2000
expect_err 'simulate needs a kind' 'Usage' "$FC" simulate
expect_err 'two record files' 'Usage' "$FC" check "$EX/hoard-of-veltis.txt" "$EX/dated-drachms.txt"

echo
printf '%d passed, %d failed\n' "$pass" "$fail"
((fail == 0))
