# common.awk: shared by every Flanchain program.
#   * reading and checking a die-study record (one coin per line)
#   * a portable random-number generator (the same numbers under any awk)
#   * small helpers: sorting, maths, formatting
#
# Record format, one coin per line ('#' starts a comment):
#   COIN OBVERSE REVERSE [oflaws=a,b] [rflaws=c] [weight=17.12] [date=-140]
# Names are 1 to 32 characters of letters, digits, '_', '.', '-'.
# Nothing in the record is ever executed: it is split into fields and checked.

BEGIN {
    MAX_LINES = 20000; MAX_COINS = 5000; MAX_DIES = 1500; MAX_FLAWS = 24
    NC = 0; NO = 0; NRV = 0; HAS_DATE = 0; HAS_RFLAW = 0; HAS_OFLAW = 0; HAS_WEIGHT = 0
    FAILED = 0
}

function fail(msg) {
    printf "flanchain: %s\n", msg > "/dev/stderr"
    FAILED = 1
    exit 2
}

function warn(msg) { printf "flanchain: warning: %s\n", msg > "/dev/stderr" }

# (mawk mishandles some {m,n} intervals, so lengths are checked separately)
function valid_name(s) { return length(s) <= 32 && s ~ /^[A-Za-z0-9][A-Za-z0-9_.-]*$/ }

# Turns "b,a,b" into the canonical ",a,b," (sorted, no repeats), so subset tests are index() calls.
function canon_flaws(list, lineno,    parts, n, i, k, seen, arr, m, out) {
    n = split(list, parts, ",")
    if (n < 1 || n > MAX_FLAWS) fail("line " lineno ": a flaw list holds 1 to " MAX_FLAWS " names")
    m = 0
    for (i = 1; i <= n; i++) {
        if (!valid_name(parts[i])) fail("line " lineno ": flaw names use letters, digits, '_', '.', '-' (1-32 characters)")
        if (!(parts[i] in seen)) { seen[parts[i]] = 1; arr[++m] = parts[i] }
    }
    sort_str(m, arr)
    out = ","
    for (k = 1; k <= m; k++) out = out arr[k] ","
    return out
}

function flaw_count(s,    tmp) { if (s == "" || s == ",") return 0; return split(substr(s, 2, length(s) - 2), tmp, ",") }

# Is every flaw of a also in b?  Both are canonical strings.
function flaw_subset(a, b,    n, i, parts) {
    if (a == "" || a == ",") return 1
    n = split(substr(a, 2, length(a) - 2), parts, ",")
    for (i = 1; i <= n; i++) if (index(b, "," parts[i] ",") == 0) return 0
    return 1
}

# Reads one line of the record into the coin arrays C_*.  Returns 1 if a coin was read.
function parse_line(    i, key, val, eq, seenkey, o, r) {
    if (NR > MAX_LINES) fail("the record has more than " MAX_LINES " lines")
    sub(/\r$/, "")
    sub(/#.*/, "")
    if ($0 ~ /^[ \t]*$/) return 0
    if ($0 ~ /[^ -~\t]/) fail("line " NR ": only plain printable characters are allowed")
    if (NF < 3) fail("line " NR ": expected COIN OBVERSE REVERSE [key=value ...]")
    if (NF > 7) fail("line " NR ": too many fields")
    for (i = 1; i <= 3; i++)
        if (!valid_name($i)) fail("line " NR ": names use letters, digits, '_', '.', '-' (1-32 characters, not starting with a symbol)")
    if ($1 in COIN_SEEN) fail("line " NR ": coin " $1 " appears twice")
    if (NC >= MAX_COINS) fail("the record has more than " MAX_COINS " coins")
    COIN_SEEN[$1] = 1
    NC++
    C_ID[NC] = $1
    if (!($2 in OIDX)) { if (NO >= MAX_DIES) fail("more than " MAX_DIES " obverse dies"); OIDX[$2] = ++NO; ONAME[NO] = $2 }
    if (!($3 in RIDX)) { if (NRV >= MAX_DIES) fail("more than " MAX_DIES " reverse dies"); RIDX[$3] = ++NRV; RNAME[NRV] = $3 }
    C_O[NC] = OIDX[$2]; C_R[NC] = RIDX[$3]
    C_OF[NC] = ","; C_RF[NC] = ","; C_W[NC] = ""; C_DATE[NC] = ""
    for (i = 4; i <= NF; i++) {
        eq = index($i, "=")
        if (eq < 2) fail("line " NR ": extra fields must look like key=value")
        key = substr($i, 1, eq - 1); val = substr($i, eq + 1)
        if (key in seenkey) fail("line " NR ": " key " is given twice")
        seenkey[key] = 1
        if (key == "oflaws") { C_OF[NC] = canon_flaws(val, NR); HAS_OFLAW = 1 }
        else if (key == "rflaws") { C_RF[NC] = canon_flaws(val, NR); HAS_RFLAW = 1 }
        else if (key == "weight") {
            if (length(val) > 9 || val !~ /^[0-9]+(\.[0-9]+)?$/ || val + 0 <= 0 || val + 0 > 1000) fail("line " NR ": weight is grams, above 0 and at most 1000")
            C_W[NC] = val + 0; HAS_WEIGHT = 1
        } else if (key == "date") {
            if (length(val) > 5 || val !~ /^-?[0-9]+$/ || val + 0 < -3000 || val + 0 > 3000) fail("line " NR ": date is a whole year from -3000 to 3000")
            C_DATE[NC] = val + 0; HAS_DATE = 1
        } else fail("line " NR ": unknown key (use oflaws, rflaws, weight or date)")
    }
    return 1
}

function require_coins() { if (NC == 0) fail("the record holds no coins") }

# ---------- random numbers: Park and Miller's minimal standard generator ----------
# 16807 * x stays below 2^53, so every awk computes exactly the same sequence.
function rng_seed(s) { s = int(s); if (s < 0) s = -s; RNG_X = s % 2147483646 + 1 }
function rng() { RNG_X = (16807 * RNG_X) % 2147483647; return RNG_X / 2147483647 }
function rint(n) { return 1 + int(rng() * n) }           # 1..n
function rnorm(   u, v) { u = rng(); v = rng(); return sqrt(-2 * log(u)) * cos(6.283185307179586 * v) }
# Gamma(shape k, scale 1) by Marsaglia and Tsang (2000); shape below 1 via the boost u^(1/k).
function rgamma(k,    d, c, x, v, u) {
    if (k < 1) return rgamma(k + 1) * rng() ^ (1 / k)
    d = k - 1 / 3; c = 1 / sqrt(9 * d)
    while (1) {
        do { x = rnorm(); v = 1 + c * x } while (v <= 0)
        v = v * v * v; u = rng()
        if (u < 1 - 0.0331 * x * x * x * x) return d * v
        if (log(u) < 0.5 * x * x + d * (1 - v + log(v))) return d * v
    }
}

# ---------- helpers ----------
function abs(x) { return x < 0 ? -x : x }
function max(a, b) { return a > b ? a : b }
function min(a, b) { return a < b ? a : b }
function ceil(x,    t) { t = int(x); return (t < x) ? t + 1 : t }
function rep(s, n,    out) { out = ""; while (n-- > 0) out = out s; return out }
function fmt(x) {
    if (x == "inf") return "inf"
    if (x == "") return "-"
    if (abs(x) >= 1000) return sprintf("%.0f", x)
    if (abs(x) >= 100) return sprintf("%.1f", x)
    return sprintf("%.2f", x)
}

# Shell sort of idx[1..n] by key[idx[]] ascending; ties keep the smaller idx first.
function sort_idx(n, idx, key,    gap, i, j, t) {
    for (gap = int(n / 2); gap > 0; gap = int(gap / 2))
        for (i = gap + 1; i <= n; i++) {
            t = idx[i]
            for (j = i; j > gap && (key[idx[j - gap]] > key[t] || (key[idx[j - gap]] == key[t] && idx[j - gap] > t)); j -= gap)
                idx[j] = idx[j - gap]
            idx[j] = t
        }
}

function sort_str(n, a,    i, j, t) {
    for (i = 2; i <= n; i++) { t = a[i]; for (j = i; j > 1 && a[j - 1] > t; j--) a[j] = a[j - 1]; a[j] = t }
}

function sort_num(n, a,    gap, i, j, t) {
    for (gap = int(n / 2); gap > 0; gap = int(gap / 2))
        for (i = gap + 1; i <= n; i++) { t = a[i]; for (j = i; j > gap && a[j - gap] > t; j -= gap) a[j] = a[j - gap]; a[j] = t }
}

# Percentile (0..1) of a sorted array a[1..n] by linear interpolation.
function pctl(n, a, p,    h, lo) {
    if (n < 1) return ""
    h = 1 + (n - 1) * p; lo = int(h)
    if (lo >= n) return a[n]
    return a[lo] + (h - lo) * (a[lo + 1] - a[lo])
}

# Kendall's tau between x[1..n] and y[1..n] (tau-a; O(n^2), fine for a few hundred dies).
function kendall(n, x, y,    i, j, s, c) {
    if (n < 2) return 0
    s = 0
    for (i = 1; i < n; i++) for (j = i + 1; j <= n; j++) {
        c = (x[i] - x[j]) * (y[i] - y[j])
        s += (c > 0) - (c < 0)
    }
    return 2 * s / (n * (n - 1))
}
