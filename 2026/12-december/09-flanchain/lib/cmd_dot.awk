# cmd_dot.awk: the die-link graph as Graphviz DOT, obverse dies in seriated order left to right.
# Names are already restricted to [A-Za-z0-9_.-], and are quoted all the same.

{ parse_line() }

END {
    if (FAILED) exit 2
    require_coins()
    obverse_dates(); build_constraints(); use_record()
    seriate(0, 0, seed)
    print "graph flanchain {"
    print "  rankdir=LR; node [fontname=\"Helvetica\", fontsize=10];"
    for (c = 1; c <= SER_NC; c++) {
        printf "  subgraph cluster_%d { label=\"chain %d\"; color=\"#bbbbbb\";\n", c, c
        for (p = 1; p <= SER_M[c]; p++) {
            o = SER_ORD[c, p]
            printf "    \"O:%s\" [shape=box, style=filled, fillcolor=\"#f2d388\", label=\"%s\"];\n", ONAME[o], ONAME[o]
        }
        for (r = 1; r <= NRV; r++) if ((r in RPRES) && COMP_OF[RL_O[r, 1]] == c)
            printf "    \"R:%s\" [shape=ellipse, style=filled, fillcolor=\"#c9d6e8\", label=\"%s\"];\n", RNAME[r], RNAME[r]
        for (p = 2; p <= SER_M[c]; p++)
            printf "    \"O:%s\" -- \"O:%s\" [style=invis, weight=10];\n", ONAME[SER_ORD[c, p - 1]], ONAME[SER_ORD[c, p]]
        print "  }"
    }
    for (r = 1; r <= NRV; r++) for (k = 1; k <= RL_N[r]; k++) {
        o = RL_O[r, k]
        printf "  \"O:%s\" -- \"R:%s\" [label=\"%d\"];\n", ONAME[o], RNAME[r], LINKC[o, r]
    }
    print "}"
}
