package throngcast;

import java.util.ArrayList;
import java.util.List;

/**
 * Gate metering by a chance-constrained linear programme.
 *
 * <p>Below jam conditions the crowd model is linear in the people inside and in the admissions:
 * N(t+1) = A_s N(t) + B u(t), where A_s holds scenario s's dwell times and route shares. A is a positive
 * system (all entries ≥ 0), so the density of every zone at every time is
 * N_s(t) = base_s(t) + Σ_v R_s,v(t) u_v with R ≥ 0: admitting fewer people can never raise any density.
 *
 * <p>Each ensemble member is one scenario. The plan maximises the people admitted (earlier slightly
 * preferred) subject to every design scenario staying under the limit in every zone at every step, the gates'
 * capacities and the queue actually being there. That is the scenario approach to chance constraints
 * (Calafiore and Campi 2006; Campi and Garatti 2008), whose guarantee is reported. Rows are generated lazily
 * (Kelley's cutting planes): solve, find each scenario's worst violation, add it, repeat.
 *
 * <p>Because the true model has door capacities and jam effects the linear one ignores, the plan is then
 * checked on held-out members with the full nonlinear model, and the limit used for design is backed off
 * until the held-out exceedance rate is within the target (constraint back-off).
 */
final class Meter {
    /** The chosen plan and how it performed. */
    static final class Plan {
        double[][] rate;            // [step][entrance] people/s
        double[] blockRate;         // decision vector [entrance * blocks + block]
        int blocks, blockSteps, designScenarios, validationScenarios, unavoidable, rounds, rows;
        double backoff, plannedAdmissions, epsGuarantee;
        double pOverPlan, cpUpper, pOverOpen, pOverClosed;
        double admittedPlan, admittedOpen;
        double target;
    }

    private Meter() { }

    /** Scenario data for the linear model. */
    static final class Scen {
        double[] n0, f, beta, area;
        double[][] base;            // [t][zone] with gates shut
        double[][][] resp;          // [entrance][t][zone] response to 1 person/s during block 0
    }

    static Plan plan(Model m, double[][] ens, double t0, int steps, int blockSteps, double target, long seed, Deadline dl) {
        if (m.ng == 0) throw new IllegalArgumentException("the venue has no entrances to meter");
        if (blockSteps < 1 || blockSteps > steps) throw new IllegalArgumentException("block length must be 1..horizon steps");
        if (!(target > 0 && target < 0.5)) throw new IllegalArgumentException("target exceedance must be in (0, 0.5)");
        int blocks = (steps + blockSteps - 1) / blockSteps;
        int d = m.ng * blocks;
        if (d > 400) throw new IllegalArgumentException("too many decisions: use longer blocks or a shorter horizon");
        List<double[]> design = new ArrayList<>(), valid = new ArrayList<>();
        for (int k = 0; k < ens.length; k++) (k % 2 == 0 ? design : valid).add(ens[k]);
        double[] avail = availability(m, ens, t0, blocks, blockSteps);
        double[] cap = new double[m.ng];
        for (int g = 0; g < m.ng; g++) cap[g] = m.v.entrances.get(g).capacity();

        Plan best = null;
        double[] backoffs = {0, 0.05, 0.1, 0.15, 0.2, 0.3, 0.4, 0.55, 0.7};
        Forecast open = Forecast.run(m, valid.toArray(new double[0][]), t0, steps, null, seed + 1, dl);
        double[][] shut = new double[steps][m.ng];
        Forecast closed = Forecast.run(m, valid.toArray(new double[0][]), t0, steps, shut, seed + 1, dl);
        for (double bo : backoffs) {
            Plan p = solve(m, design, steps, blockSteps, blocks, cap, avail, (1 - bo) * m.v.limit, dl);
            p.backoff = bo;
            p.target = target;
            Forecast fc = Forecast.run(m, valid.toArray(new double[0][]), t0, steps, p.rate, seed + 1, dl);
            int over = countOver(m, fc);
            p.validationScenarios = valid.size();
            p.pOverPlan = (double) over / valid.size();
            p.cpUpper = Stats.clopperPearsonUpper(over, valid.size(), 0.95);
            p.pOverOpen = (double) countOver(m, open) / valid.size();
            p.pOverClosed = (double) countOver(m, closed) / valid.size();
            p.admittedPlan = admitted(m, valid, fc);
            p.admittedOpen = admitted(m, valid, open);
            p.epsGuarantee = Stats.scenarioEpsilon(p.designScenarios - p.unavoidable, d, 1e-3);
            best = p;
            if (p.pOverPlan <= Math.max(target, p.pOverClosed)) break;
        }
        return best;
    }

    /** Fraction of members whose any zone went above the limit at any time. */
    static int countOver(Model m, Forecast f) {
        int c = 0;
        for (double[] pk : f.peakDensity) {
            boolean o = false;
            for (int z = 0; z < m.nz; z++) o |= pk[z] > m.v.limit;
            if (o) c++;
        }
        return c;
    }

    /** Mean people admitted over the horizon: the growth of the entrance counters, member by member. */
    private static double admitted(Model m, List<double[]> start, Forecast f) {
        double s = 0;
        for (int k = 0; k < start.size(); k++)
            for (int g = 0; g < m.ng; g++) s += f.finalMembers[k][m.oC + g] - start.get(k)[m.oC + g];
        return s / start.size();
    }

    /** Mean people available to admit (queue now + expected arrivals) by the end of each block. */
    private static double[] availability(Model m, double[][] ens, double t0, int blocks, int bs) {
        double[] av = new double[m.ng * blocks];
        for (int g = 0; g < m.ng; g++) {
            double q = 0, th = 0;
            for (double[] x : ens) { q += x[m.oQ + g]; th += Math.exp(x[m.oT + g]); }
            q /= ens.length; th /= ens.length;
            double cum = q;
            for (int b = 0; b < blocks; b++) {
                for (int s = b * bs; s < (b + 1) * bs; s++) cum += m.v.entrances.get(g).rate(t0 + s * m.dt) * th * m.dt;
                av[g * blocks + b] = cum;
            }
        }
        return av;
    }

    static Scen scenario(Model m, double[] x, int steps, int bs) {
        Scen s = new Scen();
        s.n0 = new double[m.nz]; s.f = new double[m.nz]; s.area = new double[m.nz];
        for (int z = 0; z < m.nz; z++) { s.n0[z] = x[m.oN + z]; s.f[z] = m.moveFraction(x, z); s.area[z] = m.v.zones.get(z).area(); }
        s.beta = m.shares(x);
        s.base = simulate(m, s, s.n0, null, -1, steps, bs, 0);
        s.resp = new double[m.ng][][];
        for (int g = 0; g < m.ng; g++) s.resp[g] = simulate(m, s, new double[m.nz], null, g, steps, bs, 0);
        return s;
    }

    /**
     * Linear model run. With {@code unitGate >= 0}: response to 1 person/s at that gate during the first block.
     * Otherwise admissions follow {@code u} ({@code blocks} blocks; null or past the plan means gates shut).
     */
    static double[][] simulate(Model m, Scen s, double[] n0, double[] u, int unitGate, int steps, int bs, int blocks) {
        double[][] out = new double[steps + 1][];
        double[] n = n0.clone();
        out[0] = n.clone();
        for (int t = 0; t < steps; t++) {
            double[] nn = n.clone();
            for (int l = 0; l < m.nl; l++) {
                Venue.Link ln = m.v.links.get(l);
                double fl = s.beta[l] * s.f[ln.from()] * n[ln.from()];
                nn[ln.from()] -= fl;
                if (!ln.isExit()) nn[ln.to()] += fl;
            }
            for (int g = 0; g < m.ng; g++) {
                double rate = unitGate >= 0 ? (g == unitGate && t < bs ? 1 : 0)
                        : (u == null || t / bs >= blocks ? 0 : u[g * blocks + t / bs]);
                nn[m.v.entrances.get(g).to()] += rate * m.dt;
            }
            n = nn;
            out[t + 1] = n.clone();
        }
        return out;
    }

    private static Plan solve(Model m, List<double[]> design, int steps, int bs, int blocks, double[] cap, double[] avail,
                              double limit, Deadline dl) {
        int d = m.ng * blocks;
        // constraints cover the plan's horizon; the plan is meant to be re-solved every block (receding
        // horizon), which is what deals with people admitted late in the horizon
        int checked = steps;
        List<Scen> sc = new ArrayList<>();
        int unavoidable = 0;
        // a scenario that crosses the real limit even with every gate shut cannot be helped by gates: it is
        // reported (P(over) with gates shut) and left out, so it does not force the plan to close for nothing
        for (double[] x : design) {
            Scen s = scenario(m, x, checked, bs);
            boolean hopeless = false;
            for (int t = 1; t <= checked && !hopeless; t++)
                for (int z = 0; z < m.nz; z++) if (s.base[t][z] > m.v.limit * s.area[z]) { hopeless = true; break; }
            if (hopeless) unavoidable++; else sc.add(s);
            if (dl != null) dl.check();
        }
        List<double[]> rows = new ArrayList<>();
        List<Double> rhs = new ArrayList<>();
        for (int g = 0; g < m.ng; g++) {
            for (int b = 0; b < blocks; b++) {
                double[] r = new double[d];
                r[g * blocks + b] = 1;
                rows.add(r); rhs.add(cap[g]);
                double[] q = new double[d];
                for (int b2 = 0; b2 <= b; b2++) q[g * blocks + b2] = bs * m.dt;
                rows.add(q); rhs.add(Math.max(0, avail[g * blocks + b]));
            }
        }
        double[] c = new double[d];
        for (int g = 0; g < m.ng; g++) for (int b = 0; b < blocks; b++) c[g * blocks + b] = bs * m.dt * (1 - 0.001 * b);
        Simplex.Result res = null;
        int rounds = 0;
        while (true) {
            res = Simplex.maximise(c, rows.toArray(new double[0][]), rhs.stream().mapToDouble(Double::doubleValue).toArray());
            if (res.status() != Simplex.Status.OPTIMAL) throw new IllegalStateException("metering LP is unbounded");
            int added = 0;
            for (Scen s : sc) {
                double[][] traj = simulate(m, s, s.n0, res.x(), -1, checked, bs, blocks);
                double worst = 1e-7;
                int wt = -1, wz = -1;
                for (int t = 1; t <= checked; t++)
                    for (int z = 0; z < m.nz; z++) {
                        double viol = (traj[t][z] - limit * s.area[z]) / s.area[z];
                        if (viol > worst) { worst = viol; wt = t; wz = z; }
                    }
                if (wt < 0) continue;
                double[] r = new double[d];
                for (int g = 0; g < m.ng; g++)
                    for (int b = 0; b < blocks; b++) {
                        int lag = wt - b * bs;
                        if (lag > 0) r[g * blocks + b] = s.resp[g][lag][wz];
                    }
                // response to block b at time wt equals the block-0 response at wt - b*bs (time invariance)
                rows.add(r);
                rhs.add(Math.max(0, limit * s.area[wz] - s.base[wt][wz]));
                added++;
            }
            rounds++;
            if (added == 0 || rounds > 400) break;
            if (dl != null) dl.check();
        }
        Plan p = new Plan();
        p.blockRate = res.x();
        p.blocks = blocks; p.blockSteps = bs; p.rounds = rounds; p.rows = rows.size();
        p.designScenarios = design.size(); p.unavoidable = unavoidable;
        p.rate = new double[steps][m.ng];
        double adm = 0;
        for (int t = 0; t < steps; t++)
            for (int g = 0; g < m.ng; g++) { p.rate[t][g] = res.x()[g * blocks + t / bs]; adm += p.rate[t][g] * m.dt; }
        p.plannedAdmissions = adm;
        return p;
    }
}
