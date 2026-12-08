# cmd_states.awk: each die's flaw history, its conflicts, and the "A before B" facts it implies.
# Variables: ascii (0/1).

{ parse_line() }

END {
    if (FAILED) exit 2
    require_coins()
    if (!HAS_RFLAW && !HAS_OFLAW) { print "No die states in this record (add oflaws=... or rflaws=... to coins)."; exit 0 }
    ARROW = ascii ? " -> " : " \342\206\222 "
    build_constraints()
    show("Reverse", "R", NRV, RNAME, ONAME)
    show("Obverse", "O", NO, ONAME, RNAME)
    printf "\nObverse order implied by reverse-die states (%d pairs):\n", PCN
    if (PCN == 0) print "  none: no reverse die shows a flaw change across two obverse dies"
    shown = 0
    for (k = 1; k <= PCN; k++) {
        a = PC_A[k]; b = PC_B[k]
        if (shown++ < 40) printf "  %-8s before %-8s (evidence %d)%s\n", ONAME[a], ONAME[b], PC_W[k], (contra(a, b) ? "  CONTRADICTED by the opposite pair" : "")
    }
    if (shown > 40) printf "  ... %d more\n", shown - 40
    if (RPCN > 0) printf "Reverse-die order implied by obverse-die states: %d pairs (shown per die above)\n", RPCN
}

function contra(a, b,    k) { for (k = 1; k <= PCN; k++) if (PC_A[k] == b && PC_B[k] == a) return 1; return 0 }

function show(label, pfx, nd, NAME, PNAME,    x, k, line, parts, np, i, any, bad) {
    any = 0; bad = 0
    for (x = 1; x <= nd; x++) {
        if (STN[pfx, x] < 2 && !(STN[pfx, x] == 1 && STSET[pfx, x, 1] != ",")) continue
        if (!any) { printf "\n%s dies with flaws:\n", label; any = 1 }
        line = ""
        for (k = 1; k <= STN[pfx, x]; k++) line = line (k > 1 ? ARROW : "") flaw_pretty(STSET[pfx, x, k])
        printf "  %-8s %s\n", NAME[x], line
        line = ""
        for (k = 1; k <= STN[pfx, x]; k++) {
            np = split(STPART[pfx, x, k], parts, " ")
            line = line (k > 1 ? " | " : "")
            for (i = 1; i <= np; i++) line = line (i > 1 ? " " : "") PNAME[parts[i]]
        }
        printf "  %-8s   with: %s\n", "", line
        if (STCONF[pfx, x] > 0) { bad++; printf "  %-8s   CONFLICT: %d pair%s of states not nested, e.g. %s (misread flaw, or two dies?)\n", "", STCONF[pfx, x], (STCONF[pfx, x] == 1 ? "" : "s"), pretty_pair(STEX[pfx, x]) }
    }
    if (any && bad == 0) printf "  every %s die's states are nested: consistent\n", tolower(label)
}

function pretty_pair(s,    p) { split(s, p, " vs "); return flaw_pretty(p[1]) " vs " flaw_pretty(p[2]) }
