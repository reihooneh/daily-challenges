#!/bin/sh
# Command-line tests: every subcommand runs, bad input fails cleanly
# (exit 1 or 2, never a crash), and the map is a valid PNG.
set -u
BIN=${1:-./untrample}
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
pass=0
fail=0
ok() { if "$@" >/dev/null 2>&1; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL (should pass): $*"; fi; }
bad() {
    "$@" >/dev/null 2>&1
    rc=$?
    if [ "$rc" -eq 1 ] || [ "$rc" -eq 2 ]; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL (rc=$rc): $*"; fi
}

ok "$BIN" groups
ok "$BIN" link examples/crossing.csv
ok "$BIN" measure examples/sim6.csv
ok "$BIN" speed examples/sim6.csv --group theropod-large
ok "$BIN" exact examples/crossing.csv
ok "$BIN" simulate --tracks 3 --clutter 2 --seed 4
ok "$BIN" check --sites 2
ok "$BIN" link examples/sim6.csv --png "$T/map.png"

bad "$BIN"
bad "$BIN" frobnicate
bad "$BIN" link
bad "$BIN" link /nonexistent.csv
bad "$BIN" link /
bad "$BIN" link /dev/zero
bad "$BIN" link examples/crossing.csv --group 'x;rm -rf /'
bad "$BIN" link examples/crossing.csv --seed -5
bad "$BIN" link examples/crossing.csv --seed 1e400
bad "$BIN" link examples/crossing.csv --birth nan
bad "$BIN" link examples/crossing.csv --effort 0x10
bad "$BIN" link examples/crossing.csv --effort 1000
bad "$BIN" link examples/crossing.csv --png "$T/map.svg"
bad "$BIN" link examples/crossing.csv --png /proc/self/mem.png
bad "$BIN" link examples/crossing.csv --png
bad "$BIN" simulate --tracks 999
bad "$BIN" exact examples/sim6.csv
mkfifo "$T/fifo.csv" && bad "$BIN" link "$T/fifo.csv"
ln -s "$PWD/examples/crossing.csv" "$T/link.csv" && bad "$BIN" link "$T/link.csv"
ln -s "$T/target.png" "$T/evil.png" && bad "$BIN" link examples/crossing.csv --png "$T/evil.png"
[ ! -e "$T/target.png" ] && pass=$((pass + 1)) || { fail=$((fail + 1)); echo "FAIL: symlink target written"; }
head -c 2000000 /dev/urandom > "$T/big.csv" && bad "$BIN" link "$T/big.csv"
printf 'id,x,y,length\n\001\002,0,0,0.3\n' > "$T/bin.csv" && bad "$BIN" link "$T/bin.csv"

if command -v python3 >/dev/null 2>&1 && python3 -c 'import PIL' 2>/dev/null; then
    if python3 -I -c 'import sys; from PIL import Image; im = Image.open(sys.argv[1]); im.load(); assert im.size[0] > 100' "$T/map.png"; then
        pass=$((pass + 1))
    else
        fail=$((fail + 1)); echo "FAIL: map.png does not decode"
    fi
fi

echo "cli: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
