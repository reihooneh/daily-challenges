package throngcast;

/**
 * The crowd model: a pedestrian cell transmission model on the venue graph (Daganzo 1994, adapted to
 * pedestrian areas as in Hänseler, Bierlaire, Farooq and Mühlematter 2014).
 *
 * <p>Each ensemble member is one augmented state vector x holding
 * <pre>
 *   N[z]      people in each zone
 *   Q[g]      people queuing outside each entrance
 *   C[f]      people that crossed each flow (entrance or link) since its counter last reported
 *   lnθ[g]    log arrival-rate multiplier per entrance (unknown: how many really come)
 *   lnτ[z]    log mean dwell time per zone (unknown: how long people stay)
 *   lnβ[l]    log route weight per link (unknown: where people go next)
 * </pre>
 * Parameters live in the state so the ensemble Kalman filter learns them jointly with the crowd
 * (state augmentation, Evensen 2009, ch. 7).
 *
 * <p>One step of length Δ: arrivals join the gate queues; a fraction 1 - exp(-Δ/τ) of each zone wants to
 * move on and splits over its links by β; every doorway passes at most w·q_max·Δ (sending), and a zone
 * at density k accepts at most w·supply(k)·Δ through each inbound doorway and never more than its
 * remaining space (receiving). Over-subscribed zones scale all inbound flows proportionally.
 */
final class Model {
    final Venue v;
    final double dt;
    final int nz, ng, nl, nf;
    final int oN, oQ, oC, oT, oD, oS, n;
    final boolean[] shareOn;
    /** Parameter random-walk sd per sqrt(10 min) on the log scale, so the filter can track drift. */
    double paramWalk = 0.04;

    Model(Venue v) {
        this.v = v;
        this.dt = v.step;
        nz = v.nz(); ng = v.ng(); nl = v.nl(); nf = v.nflows();
        oN = 0; oQ = nz; oC = oQ + ng; oT = oC + nf; oD = oT + ng; oS = oD + nz; n = oS + nl;
        shareOn = new boolean[nl];
        for (int l = 0; l < nl; l++) shareOn[l] = v.links.get(l).share() > 0;
    }

    /** A draw from the prior: uncertain start occupancy, arrival multiplier, dwell times and route shares. */
    double[] prior(Rng rng) {
        double[] x = new double[n];
        for (int z = 0; z < nz; z++) {
            Venue.Zone zn = v.zones.get(z);
            double s = v.startSd;
            x[oN + z] = Math.min(zn.start() * Math.exp(s * rng.normal() - 0.5 * s * s), 0.95 * Diagram.KMAX * zn.area());
            x[oD + z] = Math.log(zn.dwell()) + v.dwellSd * rng.normal();
        }
        for (int g = 0; g < ng; g++) {
            x[oQ + g] = v.entrances.get(g).queue();
            double s = v.arrivalSd;
            x[oT + g] = s * rng.normal() - 0.5 * s * s;
        }
        double[] base = v.normalisedShares();
        for (int z = 0; z < nz; z++) {
            int cnt = 0;
            for (int l = 0; l < nl; l++) if (v.links.get(l).from() == z && shareOn[l]) cnt++;
            if (cnt == 0) continue;
            double[] alpha = new double[cnt];
            int[] idx = new int[cnt];
            int k = 0;
            for (int l = 0; l < nl; l++) if (v.links.get(l).from() == z && shareOn[l]) { idx[k] = l; alpha[k++] = v.shareConc * base[l]; }
            double[] d = rng.dirichlet(alpha);
            for (int i = 0; i < cnt; i++) x[oS + idx[i]] = Math.log(Math.max(d[i], 1e-9));
        }
        return x;
    }

    /** The prior mean state (parameters at their nominal values); used by the "no data" plan. */
    double[] nominal() {
        double[] x = new double[n];
        for (int z = 0; z < nz; z++) { x[oN + z] = v.zones.get(z).start(); x[oD + z] = Math.log(v.zones.get(z).dwell()); }
        for (int g = 0; g < ng; g++) x[oQ + g] = v.entrances.get(g).queue();
        double[] base = v.normalisedShares();
        for (int l = 0; l < nl; l++) x[oS + l] = shareOn[l] ? Math.log(Math.max(base[l], 1e-9)) : 0;
        return x;
    }

    /** Normalised route shares for this member (softmax of lnβ over each zone's enabled links). */
    double[] shares(double[] x) {
        double[] mx = new double[nz];
        java.util.Arrays.fill(mx, Double.NEGATIVE_INFINITY);
        for (int l = 0; l < nl; l++) if (shareOn[l]) mx[v.links.get(l).from()] = Math.max(mx[v.links.get(l).from()], x[oS + l]);
        double[] tot = new double[nz];
        double[] s = new double[nl];
        for (int l = 0; l < nl; l++) if (shareOn[l]) { s[l] = Math.exp(x[oS + l] - mx[v.links.get(l).from()]); tot[v.links.get(l).from()] += s[l]; }
        for (int l = 0; l < nl; l++) if (shareOn[l]) s[l] /= tot[v.links.get(l).from()];
        return s;
    }

    /** Fraction of a zone that sets off during one step. */
    double moveFraction(double[] x, int z) { return 1 - Math.exp(-dt / Math.exp(x[oD + z])); }

    /** Keeps a state physically meaningful after an analysis update. */
    void project(double[] x) {
        for (int z = 0; z < nz; z++) {
            double cap = Diagram.KMAX * v.zones.get(z).area();
            x[oN + z] = Math.max(0, Math.min(x[oN + z], 0.999 * cap));
            x[oD + z] = Math.max(Math.log(5), Math.min(x[oD + z], Math.log(2e5)));
        }
        for (int g = 0; g < ng; g++) {
            x[oQ + g] = Math.max(0, x[oQ + g]);
            x[oT + g] = Math.max(-4, Math.min(x[oT + g], 3));
        }
        for (int f = 0; f < nf; f++) x[oC + f] = Math.max(0, x[oC + f]);
        for (int l = 0; l < nl; l++) x[oS + l] = shareOn[l] ? Math.max(-20, Math.min(x[oS + l], 20)) : 0;
    }

    /**
     * Advances one member by one step starting at time t (seconds).
     *
     * @param meter admission-rate caps per entrance in people/s (null = gates run at capacity)
     * @param rng   noise source, or null for the deterministic (mean-arrival, no-walk) version
     */
    void step(double[] x, double t, double[] meter, Rng rng) {
        // arrivals and parameter drift
        for (int g = 0; g < ng; g++) {
            double mu = v.entrances.get(g).rate(t) * Math.exp(x[oT + g]) * dt;
            x[oQ + g] += rng == null ? mu : rng.poisson(mu);
        }
        if (rng != null && paramWalk > 0) {
            double s = paramWalk * Math.sqrt(dt / 600);
            for (int g = 0; g < ng; g++) x[oT + g] += s * rng.normal();
            for (int z = 0; z < nz; z++) x[oD + z] += s * rng.normal();
        }
        double[] beta = shares(x);
        double[] k = new double[nz];
        for (int z = 0; z < nz; z++) k[z] = x[oN + z] / v.zones.get(z).area();
        double[] flow = new double[nf];
        double[] inbound = new double[nz];
        // sending, capped by the downstream doorway supply
        for (int g = 0; g < ng; g++) {
            Venue.Entrance e = v.entrances.get(g);
            double cap = e.capacity() * dt;
            double rate = meter == null ? cap : Math.min(cap, Math.max(0, meter[g]) * dt);
            double f = Math.min(x[oQ + g], Math.min(rate, cap * Diagram.supply(k[e.to()]) / Diagram.QMAX));
            flow[g] = f; inbound[e.to()] += f;
        }
        for (int l = 0; l < nl; l++) {
            Venue.Link ln = v.links.get(l);
            int from = ln.from();
            double want = beta[l] * x[oN + from] * moveFraction(x, from);
            double cap = ln.width() * Diagram.QMAX * dt;
            if (!ln.isExit()) cap = Math.min(cap, ln.width() * Diagram.supply(k[ln.to()]) * dt);
            double f = Math.min(want, cap);
            flow[ng + l] = f;
            if (!ln.isExit()) inbound[ln.to()] += f;
        }
        // receiving: never more than the space left in the zone
        double[] scale = new double[nz];
        for (int z = 0; z < nz; z++) {
            double room = Math.max(0, 0.999 * Diagram.KMAX * v.zones.get(z).area() - x[oN + z]);
            scale[z] = inbound[z] > room ? room / inbound[z] : 1;
        }
        for (int g = 0; g < ng; g++) flow[g] *= scale[v.entrances.get(g).to()];
        for (int l = 0; l < nl; l++) { Venue.Link ln = v.links.get(l); if (!ln.isExit()) flow[ng + l] *= scale[ln.to()]; }
        // outflow can never exceed what is there (sum of shares is 1 and moveFraction < 1, but stay safe)
        for (int g = 0; g < ng; g++) {
            Venue.Entrance e = v.entrances.get(g);
            x[oQ + g] -= flow[g];
            x[oN + e.to()] += flow[g];
            x[oC + g] += flow[g];
        }
        for (int l = 0; l < nl; l++) {
            Venue.Link ln = v.links.get(l);
            x[oN + ln.from()] -= flow[ng + l];
            if (!ln.isExit()) x[oN + ln.to()] += flow[ng + l];
            x[oC + ng + l] += flow[ng + l];
        }
        for (int z = 0; z < nz; z++) if (x[oN + z] < 0) x[oN + z] = 0;
        for (int g = 0; g < ng; g++) if (x[oQ + g] < 0) x[oQ + g] = 0;
    }

    /** People inside the venue plus queuing outside, for conservation checks. */
    double people(double[] x) {
        double s = 0;
        for (int z = 0; z < nz; z++) s += x[oN + z];
        for (int g = 0; g < ng; g++) s += x[oQ + g];
        return s;
    }

    double density(double[] x, int z) { return x[oN + z] / v.zones.get(z).area(); }
}
