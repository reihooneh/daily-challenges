# mint.awk: synthetic mints with a known truth, for calibration and tests.
#
# sim_output(D, n, shape)  D dies, die output ~ Gamma(shape) (shape 0 = all dies equal), n coins
#                          drawn from the output.  Fills SIM_CNT[1..D] (coins per die).
# sim_mint(b, life, n, stray, nflaw)
#   b obverse dies used one after another over time [0,1); reverse dies replaced after
#   exponential lives with mean life * (one obverse die's life); n surviving coins struck at uniform
#   random times; with probability stray a coin pairs with a nearby reverse die instead
#   (a second workshop, a die brought back): this breaks the consecutive-ones pattern.
#   Each reverse die gains nflaw flaws evenly through its life.  Fills the record arrays C_* as
#   if they had been read from a file, with TRUE_O[obverse index] = true position.

function sim_output(D, n, shape,    i, w, cum, tot, u, lo, hi, mid, k) {
    tot = 0
    for (i = 1; i <= D; i++) { w = (shape > 0) ? rgamma(shape) : 1; tot += w; cum[i] = tot; SIM_CNT[i] = 0 }
    for (k = 1; k <= n; k++) {
        u = rng() * tot; lo = 1; hi = D
        while (lo < hi) { mid = int((lo + hi) / 2); if (cum[mid] < u) lo = mid + 1; else hi = mid }
        SIM_CNT[lo]++
    }
}

function sim_mint(b, life, n, stray, nflaw,    t, j, TS, TE, nr, k, o, r, lo, hi, mid, d, f, frac, nf, oname, rname) {
    t = 0; nr = 0
    while (t < 1) { nr++; TS[nr] = t; t += -log(rng()) * life / b; TE[nr] = t }
    NC = 0; NO = 0; NRV = 0; HAS_RFLAW = (nflaw > 0); HAS_OFLAW = 0; HAS_DATE = 0
    split("", OIDX); split("", RIDX); split("", ONAME); split("", RNAME); split("", TRUE_O)
    for (k = 1; k <= n; k++) {
        t = rng()
        o = int(t * b) + 1
        lo = 1; hi = nr
        while (lo < hi) { mid = int((lo + hi) / 2); if (TE[mid] <= t) lo = mid + 1; else hi = mid }
        r = lo
        if (stray > 0 && rng() < stray) {
            d = rint(4); d = (d <= 2) ? d - 3 : d - 2          # -2, -1, +1, +2
            r += d; if (r < 1) r = 1; if (r > nr) r = nr
        }
        oname = "O" o; rname = "R" r
        if (!(oname in OIDX)) { OIDX[oname] = ++NO; ONAME[NO] = oname; TRUE_O[NO] = o }
        if (!(rname in RIDX)) { RIDX[rname] = ++NRV; RNAME[NRV] = rname }
        NC++; C_ID[NC] = "c" k; C_O[NC] = OIDX[oname]; C_R[NC] = RIDX[rname]
        C_OF[NC] = ","; C_RF[NC] = ","; C_DATE[NC] = ""; C_W[NC] = ""
        if (nflaw > 0) {
            frac = (t - TS[r]) / (TE[r] - TS[r]); if (frac < 0) frac = 0; if (frac > 0.999999) frac = 0.999999
            nf = int(frac * (nflaw + 1)); if (nf > nflaw) nf = nflaw
            if (nf > 0) { C_RF[NC] = ","; for (f = 1; f <= nf; f++) C_RF[NC] = C_RF[NC] "f" f "," }
        }
    }
    SIM_NREV_TRUE = nr
}
