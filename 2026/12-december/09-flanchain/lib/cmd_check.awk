# cmd_check.awk: reads and checks a record, then summarises it.

{ parse_line() }

END {
    if (FAILED) exit 2
    require_coins()
    for (k = 1; k <= NC; k++) { oc[C_O[k]]++; rc[C_R[k]]++; key = C_O[k] SUBSEP C_R[k]; if (!(key in pair)) { pair[key] = 1; npair++ } }
    for (o = 1; o <= NO; o++) if (oc[o] == 1) so++
    for (r = 1; r <= NRV; r++) if (rc[r] == 1) sr++
    use_record(); PCN = 0
    seriate(2, 0, 1)
    big = 0; singles = 0
    for (c = 1; c <= SER_NC; c++) { if (SER_M[c] > big) big = SER_M[c]; if (SER_M[c] == 1) singles++ }
    printf "Record OK: %d coins, %d obverse dies, %d reverse dies, %d die pairs\n", NC, NO, NRV, npair
    printf "  dies seen on one coin only: %d obverse, %d reverse\n", so, sr
    printf "  die-link chains: %d (largest %d obverse dies; %d unlinked)\n", SER_NC, big, singles
    printf "  extra data: %s%s%s%s\n", (HAS_OFLAW ? "obverse flaws " : ""), (HAS_RFLAW ? "reverse flaws " : ""), (HAS_DATE ? "dates " : ""), (HAS_WEIGHT ? "weights" : "")
    if (!HAS_OFLAW && !HAS_RFLAW && !HAS_DATE) print "  (no flaws or dates: the chains can be ordered but not given a direction)"
}
