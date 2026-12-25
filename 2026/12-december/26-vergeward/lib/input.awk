# input.awk - read and validate a study file. Every value is range-checked; every count is capped.
#
# Sections: [study] key = value lines, then whitespace-separated tables
# [segments] [structures] [persistence] [searcher] [surveys] [carcasses].
# After read_study(): NC cells of P["cell_m"] metres with traffic, speed, habitat, cover;
# structures, trials, surveys and carcasses in parallel arrays (see the end of this file).

function study_defaults() {
    P["name"] = "unnamed road"; P["species"] = "target species"
    P["cell_m"] = 100; P["night_share"] = 0.2; P["kill_width_m"] = 3.0; P["animal_speed_ms"] = 0.6
    P["fence_effect"] = 0.9; P["end_share"] = 0.6; P["end_reach_m"] = 400; P["anchor_funnel"] = 0.8
    P["fence_cost_per_km"] = 120000; P["end_cost"] = 15000; P["underpass_cost"] = 250000
    P["budget"] = 1000000; P["budget_step"] = 10000; P["max_fence_km"] = 5
    P["pc_u"] = 0.5; P["pc_alpha"] = 0.01
    split("cell_m night_share kill_width_m animal_speed_ms fence_effect end_share end_reach_m anchor_funnel fence_cost_per_km end_cost underpass_cost budget budget_step max_fence_km pc_u pc_alpha", PKEYS, " ")
    PLO["cell_m"] = 20;  PHI["cell_m"] = 1000
    PLO["night_share"] = 0.001; PHI["night_share"] = 1
    PLO["kill_width_m"] = 0.1; PHI["kill_width_m"] = 10
    PLO["animal_speed_ms"] = 0.01; PHI["animal_speed_ms"] = 20
    PLO["fence_effect"] = 0; PHI["fence_effect"] = 1
    PLO["end_share"] = 0; PHI["end_share"] = 1
    PLO["end_reach_m"] = 0; PHI["end_reach_m"] = 5000
    PLO["anchor_funnel"] = 0; PHI["anchor_funnel"] = 1
    PLO["fence_cost_per_km"] = 0; PHI["fence_cost_per_km"] = 1e8
    PLO["end_cost"] = 0; PHI["end_cost"] = 1e8
    PLO["underpass_cost"] = 0; PHI["underpass_cost"] = 1e9
    PLO["budget"] = 0; PHI["budget"] = 1e10
    PLO["budget_step"] = 1; PHI["budget_step"] = 1e9
    PLO["max_fence_km"] = 0.02; PHI["max_fence_km"] = 50
    PLO["pc_u"] = 0.01; PHI["pc_u"] = 10
    PLO["pc_alpha"] = 0.0001; PHI["pc_alpha"] = 0.5
}

function trim(s) { sub(/^[ \t\r]+/, "", s); sub(/[ \t\r]+$/, "", s); return s }

# Read the whole study file. `path` has already been checked by the shell wrapper
# (regular file, not a link, size capped); here we cap lines and fields again.
function read_study(path,    line, nl, sec, f, nf, k, v, key, rc, i, j) {
    study_defaults()
    NSEG = 0; NSTR = 0; NPT = 0; NST = 0; NSV = 0; NCK = 0; nl = 0; sec = ""
    while ((rc = (getline line < path)) > 0) {
        nl++
        if (nl > 200000) die("study file has more than 200000 lines")
        if (length(line) > 1000) die("line " nl " is longer than 1000 characters")
        sub(/#.*/, "", line); line = trim(line)
        if (line == "") continue
        if (line ~ /^\[[a-z]+\]$/) {
            sec = substr(line, 2, length(line) - 2)
            if (sec !~ /^(study|segments|structures|persistence|searcher|surveys|carcasses)$/) die("line " nl ": unknown section [" sec "]")
            SEEN[sec] = 1
            continue
        }
        if (sec == "") die("line " nl ": data before the first [section]")
        if (sec == "study") {
            if (index(line, "=") == 0) die("line " nl ": expected key = value")
            key = trim(substr(line, 1, index(line, "=") - 1)); v = trim(substr(line, index(line, "=") + 1))
            if (key == "name" || key == "species") {
                if (length(v) > 80) die(key " is longer than 80 characters")
                if (v ~ /[^A-Za-z0-9 ().,'\/-]/) die(key " may hold only letters, digits, spaces and ().,'/-")
                P[key] = v; continue
            }
            if (!(key in PLO)) die("line " nl ": unknown study key '" substr(key, 1, 30) "'")
            P[key] = num_in(v, PLO[key], PHI[key], key)
            continue
        }
        nf = split(line, f, /[ \t]+/)
        if (sec == "segments") {
            if (nf != 6) die("line " nl ": segments need from_km to_km traffic_vpd speed_kmh habitat cover")
            NSEG++; if (NSEG > 5000) die("more than 5000 segments")
            SG_A[NSEG] = num_in(f[1], 0, 200, "segment from_km"); SG_B[NSEG] = num_in(f[2], 0, 200, "segment to_km")
            if (SG_B[NSEG] <= SG_A[NSEG]) die("line " nl ": to_km must be greater than from_km")
            SG_T[NSEG] = num_in(f[3], 0, 200000, "traffic_vpd"); SG_V[NSEG] = num_in(f[4], 10, 130, "speed_kmh")
            SG_H[NSEG] = num_in(f[5], 0, 1, "habitat"); SG_C[NSEG] = num_in(f[6], 0, 1, "cover")
        } else if (sec == "structures") {
            if (nf != 2) die("line " nl ": structures need km type")
            if (f[2] !~ /^(underpass|culvert|bridge)$/) die("line " nl ": structure type must be underpass, culvert or bridge")
            NSTR++; if (NSTR > 2000) die("more than 2000 structures")
            STR_KM[NSTR] = num_in(f[1], 0, 200, "structure km"); STR_TY[NSTR] = f[2]
        } else if (sec == "persistence") {
            if (nf != 4) die("line " nl ": persistence needs km placed_day last_seen_day first_gone_day (or -)")
            NPT++; if (NPT > 5000) die("more than 5000 persistence trials")
            PT_KM[NPT] = num_in(f[1], 0, 200, "trial km")
            k = num_in(f[2], 0, 3650, "placed_day"); v = num_in(f[3], 0, 3650, "last_seen_day")
            if (v < k) die("line " nl ": last_seen_day is before placed_day")
            PT_LO[NPT] = v - k
            if (f[4] == "-") PT_HI[NPT] = -1
            else {
                PT_HI[NPT] = num_in(f[4], 0, 3650, "first_gone_day") - k
                if (PT_HI[NPT] <= PT_LO[NPT]) die("line " nl ": first_gone_day must be after last_seen_day")
            }
        } else if (sec == "searcher") {
            if (nf != 3) die("line " nl ": searcher needs km method found")
            if (f[2] !~ /^(drive|walk)$/) die("line " nl ": method must be drive or walk")
            if (f[3] !~ /^[01]$/) die("line " nl ": found must be 0 or 1")
            NST++; if (NST > 5000) die("more than 5000 searcher trials")
            ST_KM[NST] = num_in(f[1], 0, 200, "searcher km"); ST_DR[NST] = (f[2] == "drive"); ST_F[NST] = f[3] + 0
        } else if (sec == "surveys") {
            if (nf != 4) die("line " nl ": surveys need day from_km to_km method")
            if (f[4] !~ /^(drive|walk)$/) die("line " nl ": method must be drive or walk")
            NSV++; if (NSV > 5000) die("more than 5000 surveys")
            SV_D[NSV] = num_in(f[1], 0, 3650, "survey day"); SV_A[NSV] = num_in(f[2], 0, 200, "survey from_km")
            SV_B[NSV] = num_in(f[3], 0, 200, "survey to_km"); SV_DR[NSV] = (f[4] == "drive")
            if (SV_B[NSV] <= SV_A[NSV]) die("line " nl ": survey to_km must be greater than from_km")
            if (NSV > 1 && SV_D[NSV] < SV_D[NSV - 1]) die("line " nl ": surveys must be listed in day order")
        } else if (sec == "carcasses") {
            if (nf != 2) die("line " nl ": carcasses need day km")
            NCK++; if (NCK > 50000) die("more than 50000 carcasses")
            CK_D[NCK] = num_in(f[1], 0, 3650, "carcass day"); CK_KM[NCK] = num_in(f[2], 0, 200, "carcass km")
        }
    }
    if (rc < 0) die("cannot read the study file")
    close(path)
    build_cells()
}

function build_cells(    i, j, L, mid, cm) {
    if (!SEEN["segments"] || NSEG == 0) die("the study file has no [segments]")
    if (SG_A[1] != 0) die("segments must start at km 0")
    for (i = 2; i <= NSEG; i++) if (abs(SG_A[i] - SG_B[i - 1]) > 1e-9) die("segment " i " does not start where segment " (i - 1) " ends")
    L = SG_B[NSEG]; cm = P["cell_m"] / 1000
    NC = int(L / cm + 0.5)
    if (NC < 3) die("the road is shorter than three cells")
    if (NC > 2000) die("the road has more than 2000 cells; use larger cell_m")
    ROAD_KM = NC * cm
    j = 1
    for (i = 1; i <= NC; i++) {
        mid = (i - 0.5) * cm
        while (j < NSEG && mid >= SG_B[j]) j++
        C_T[i] = SG_T[j]; C_V[i] = SG_V[j]; C_H[i] = SG_H[j]; C_C[i] = SG_C[j]
        C_ST[i] = 0
    }
    for (i = 1; i <= NSTR; i++) {
        if (STR_KM[i] > ROAD_KM) die("structure at km " STR_KM[i] " lies beyond the road")
        C_ST[km_cell(STR_KM[i])] = 1
    }
    for (i = 1; i <= NPT; i++) if (PT_KM[i] > ROAD_KM) die("persistence trial beyond the road")
    for (i = 1; i <= NST; i++) if (ST_KM[i] > ROAD_KM) die("searcher trial beyond the road")
    if (NSV < 2) die("at least two surveys are needed (the first one is a clearance search)")
    for (i = 1; i <= NSV; i++) if (SV_A[i] > ROAD_KM + 1e-9) die("survey " i " starts beyond the road")
    link_carcasses()
}

function km_cell(km,    c) { c = int(km / (P["cell_m"] / 1000)) + 1; return c > NC ? NC : (c < 1 ? 1 : c) }

# Each carcass must have been found by a survey that covered its km on its day.
# CK_S[i] = that survey; carcasses from the clearance (first) search of a cell are set aside.
function link_carcasses(    i, s, lo, hi, mid, c, first) {
    for (c = 1; c <= NC; c++) FIRST_SV[c] = 0
    for (s = 1; s <= NSV; s++) {
        lo = km_cell(SV_A[s] + 1e-9); hi = km_cell(SV_B[s] - 1e-9)
        for (c = lo; c <= hi; c++) if (!FIRST_SV[c]) FIRST_SV[c] = s
    }
    NCLEAR = 0
    for (i = 1; i <= NCK; i++) {
        CK_S[i] = 0
        lo = 1; hi = NSV
        while (lo < hi) { mid = int((lo + hi) / 2); if (SV_D[mid] < CK_D[i]) lo = mid + 1; else hi = mid }
        for (s = lo; s <= NSV && SV_D[s] == CK_D[i]; s++)
            if (CK_KM[i] >= SV_A[s] - 1e-9 && CK_KM[i] <= SV_B[s] + 1e-9) { CK_S[i] = s; break }
        if (!CK_S[i]) die("carcass " i " (day " CK_D[i] ", km " CK_KM[i] ") matches no survey that day")
        c = km_cell(CK_KM[i]); CK_C[i] = c
        CK_CLEAR[i] = (FIRST_SV[c] == CK_S[i])
        if (CK_CLEAR[i]) NCLEAR++
    }
}

# Standardised log traffic: the covariate used by the persistence and kill-rate models.
function traffic_z(vpd) { return (log(vpd + 1) - TZ_MU) / TZ_SD }
function set_traffic_scale(    i, s, s2, x) {
    s = 0; s2 = 0
    for (i = 1; i <= NC; i++) { x = log(C_T[i] + 1); s += x; s2 += x * x }
    TZ_MU = s / NC; TZ_SD = sqrt(max(s2 / NC - TZ_MU * TZ_MU, 0))
    if (TZ_SD < 0.05) TZ_SD = 1
}
