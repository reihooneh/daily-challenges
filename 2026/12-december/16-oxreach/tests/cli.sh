#!/bin/sh
# End-to-end checks of the command line. usage: cli.sh PATH-TO-OXREACH
set -u
bin=$1
dir=$(mktemp -d) || exit 1
trap 'rm -rf "$dir"' EXIT
pass=0
bad=0

# expect STATUS PATTERN ARGS... : exit status and a pattern in the combined output
expect() {
    want=$1
    pattern=$2
    shift 2
    out=$(timeout 120 "$bin" "$@" 2>&1)
    got=$?
    if [ "$got" -eq "$want" ] && printf '%s\n' "$out" | grep -q -- "$pattern"; then
        pass=$((pass + 1))
    else
        bad=$((bad + 1))
        echo "  FAIL ($got): oxreach $*"
        printf '%s\n' "$out" | head -5
    fi
}

ok() {
    if [ "$1" -eq 0 ]; then pass=$((pass + 1)); else bad=$((bad + 1)); echo "  FAIL: $2"; fi
}

hv=examples/harrow-vale.oxn
expect 0 'Weakest bed: High dependency' pressures $hv
expect 0 'proven best for this network' surge $hv
expect 0 '20 extra high-flow patients' place 20 $hv
expect 1 "don't fit. The most is" place 500 $hv
expect 0 'plant vie  *187' outages $hv
expect 0 'to-hdu  *1\.4' calibrate $hv
expect 1 'No load tests' calibrate examples/ringed.oxn
expect 0 'error bar, weakest bed' nexttest $hv
expect 0 'Chance: ' risk $hv
expect 0 'ices before changeover' ice $hv
expect 0 'never' rooms $hv
expect 0 'hdu-bigger' upgrade $hv --budget 20000
expect 0 'ringed network rules out' surge examples/ringed.oxn --therapy cpap
expect 0 'wards' bench

# arguments
expect 0 'usage: oxreach' --help
expect 2 'no command'
expect 2 'unknown command' explode $hv
expect 2 'expected one' surge
expect 2 'unknown option' surge $hv --force yes
expect 2 'needs a value' surge $hv --seed
expect 2 'whole number' surge $hv --seed 1.5
expect 2 'growth must be' risk $hv --growth nan
expect 2 'growth must be' risk $hv --growth 1e9
expect 2 'unknown therapy' surge $hv --therapy leeches
expect 2 'whole number' place 1.5 $hv
expect 2 'too many arguments' surge $hv $hv $hv
expect 2 'needs -o' report $hv
expect 2 'regular file' pressures /dev/null
expect 2 'cannot open' pressures "$dir/missing"

# a FIFO must be refused, not waited on
mkfifo "$dir/pipe"
expect 2 'regular file' pressures "$dir/pipe"
head -c 1100000 /dev/zero | tr '\0' '#' > "$dir/big"
expect 2 'larger than 1 MB' pressures "$dir/big"
head -c 5000 /dev/urandom > "$dir/noise"
expect 2 'line' pressures "$dir/noise"

# the report: escaped, self-contained, and never written through a link
sed 's|hospital ".*"|hospital "<script>alert(1)</script> \& co"|; s|"Ward 1 Medical"|"<img src=x onerror=y>"|' \
    $hv > "$dir/evil.oxn"
expect 0 'Wrote' report "$dir/evil.oxn" -o "$dir/evil.html"
grep -q '<script' "$dir/evil.html"; [ $? -eq 1 ]; ok $? 'script tag escaped'
grep -q '<img' "$dir/evil.html"; [ $? -eq 1 ]; ok $? 'img tag escaped'
grep -q '&lt;script&gt;alert(1)&lt;/script&gt; &amp; co' "$dir/evil.html"; ok $? 'title shown as text'
grep -Eq 'nan|inf[^o]' "$dir/evil.html"; [ $? -eq 1 ]; ok $? 'no nan or inf'
grep -Eq '(src|href)="?https?:|url\(http' "$dir/evil.html"; [ $? -eq 1 ]; ok $? 'nothing loaded from elsewhere'
echo keep > "$dir/target"
ln -s "$dir/target" "$dir/link.html"
expect 2 'cannot write' report $hv -o "$dir/link.html"
[ "$(cat "$dir/target")" = keep ]; ok $? 'link target untouched'
expect 2 'cannot write\|regular' report $hv -o "$dir/pipe"

# the hash in the policy must be the hash of the stylesheet
if command -v openssl >/dev/null 2>&1; then
    want=$(sed -n "s/.*style-src 'sha256-\([^']*\)'.*/\1/p" "$dir/evil.html")
    got=$(awk '/<style>/{f=1; sub(/.*<style>/,"")} f{if(/<\/style>/){sub(/<\/style>.*/,""); printf "%s",$0; exit} print}' \
        "$dir/evil.html" | openssl dgst -sha256 -binary | openssl base64)
    [ "$want" = "$got" ]; ok $? 'style hash matches'
fi

# same seed, same answer
a=$("$bin" risk $hv --seed 7)
b=$("$bin" risk $hv --seed 7)
[ "$a" = "$b" ]; ok $? 'seeded runs repeat'

echo "cli: $pass passed, $bad failed"
[ "$bad" -eq 0 ]
