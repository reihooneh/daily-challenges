package throngcast;

import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;
import java.util.Locale;
import java.util.Random;

/** Self-contained test runner: no JUnit, so the project needs nothing but a JDK. */
public final class Tests {
    static int passed, failed;
    static Path tmp;

    public static void main(String[] args) throws Exception {
        tmp = Files.createTempDirectory("throngcast-tests");
        long t0 = System.nanoTime();
        diagrams();
        conservation();
        exactDecay();
        gateCapacity();
        jamNeverExceeded();
        linearMatchesModel();
        positiveSystem();
        enkfMatchesKalman();
        enkfBeatsOpenLoop();
        grossErrorRejected();
        simplexVersusBruteForce();
        simplexEdgeCases();
        meterPlan();
        stats();
        egressClosedForm();
        dijkstraVersusFloyd();
        sensorsExhaustive();
        venueHostile();
        venueFuzz();
        countsHostile();
        safeFiles();
        cli();
        html();
        determinism();
        System.out.printf(Locale.ROOT, "%d checks passed, %d failed (%.1f s)%n", passed, failed, (System.nanoTime() - t0) / 1e9);
        if (failed > 0) System.exit(1);
    }

    static void check(boolean ok, String what) {
        if (ok) passed++;
        else { failed++; System.out.println("FAIL: " + what); }
    }

    static void near(double got, double want, double tol, String what) {
        check(Math.abs(got - want) <= tol, what + String.format(Locale.ROOT, " (got %.6g, want %.6g +/- %.2g)", got, want, tol));
    }

    static void refused(Runnable r, String what) {
        try { r.run(); check(false, what + " should be refused"); }
        catch (IllegalArgumentException e) { check(e.getMessage() != null && !e.getMessage().isEmpty(), what); }
    }

    static Venue example() { return Venue.parse(Bench.VENUE); }

    // ------------------------------------------------------------------ physics

    static void diagrams() {
        double best = 0, arg = 0;
        for (double k = 0.01; k < 5.4; k += 1e-4) if (Diagram.flow(k) > best) { best = Diagram.flow(k); arg = k; }
        near(Diagram.QMAX, best, 1e-7, "Weidmann capacity = brute-force maximum");
        near(Diagram.KCRIT, arg, 2e-4, "critical density = brute-force argmax");
        near(Diagram.QMAX, 1.22, 0.01, "Weidmann capacity ≈ 1.22 p/(m·s) (Weidmann 1993)");
        near(Diagram.speed(Diagram.KMAX), 0, 0, "no walking at jam density");
        near(Diagram.speed(1e-12), Diagram.V0, 1e-12, "free speed 1.34 m/s");
        near(Diagram.sfpeMaxFlow(), 1.40 / (4 * 0.266), 1e-12, "SFPE maximum specific flow closed form");
        double sb = 0;
        for (double d = 0; d < 3.8; d += 1e-4) sb = Math.max(sb, Diagram.sfpeFlow(d));
        near(sb, Diagram.sfpeMaxFlow(), 1e-6, "SFPE maximum by brute force");
        near(Diagram.sfpeMaxFlow(), 1.316, 0.001, "SFPE 1.316 p/s/m (SFPE Handbook)");
        check(Diagram.supply(Diagram.KCRIT * 0.5) == Diagram.QMAX && Diagram.supply(5.0) < Diagram.QMAX, "supply flat then falling");
        for (double k = Diagram.KCRIT; k < 5.3; k += 0.01) check(Diagram.supply(k + 0.01) <= Diagram.supply(k) + 1e-12, "supply non-increasing above critical density");
        check(Diagram.fruinQueue(0.5) == 'A' && Diagram.fruinQueue(1.0) == 'B' && Diagram.fruinQueue(1.5) == 'C'
                && Diagram.fruinQueue(3.0) == 'D' && Diagram.fruinQueue(5.0) == 'E' && Diagram.fruinQueue(5.4) == 'F', "Fruin levels of service");
    }

    static void conservation() {
        Venue v = example();
        Model m = new Model(v);
        Rng r = new Rng(3);
        for (int trial = 0; trial < 20; trial++) {
            double[] x = m.prior(r);
            double start = m.people(x), arrived = 0, exited = 0;
            boolean ok = true;
            for (int s = 0; s < 400; s++) {
                double before = 0;
                for (int g = 0; g < m.ng; g++) before += x[m.oQ + g];
                double[] exitsBefore = new double[m.nl];
                for (int l = 0; l < m.nl; l++) exitsBefore[l] = x[m.oC + m.ng + l];
                double[] y = x.clone();
                m.step(x, s * m.dt, null, r);
                // arrivals = queue growth + admissions
                double admitted = 0;
                for (int g = 0; g < m.ng; g++) admitted += x[m.oC + g] - y[m.oC + g];
                double after = 0;
                for (int g = 0; g < m.ng; g++) after += x[m.oQ + g];
                arrived += after - before + admitted;
                for (int l = 0; l < m.nl; l++) if (v.links.get(l).isExit()) exited += x[m.oC + m.ng + l] - exitsBefore[l];
                for (int i = 0; i < m.oT; i++) ok &= x[i] >= 0;
            }
            near(m.people(x), start + arrived - exited, 1e-6 * (start + arrived), "people conserved, trial " + trial);
            check(ok, "no negative people or queues, trial " + trial);
        }
    }

    static void exactDecay() {
        Venue v = Venue.parse("zone a area=10000 start=1000 dwell=300\nexit out from=a width=50\n");
        Model m = new Model(v);
        double[] x = m.nominal();
        for (int s = 0; s < 60; s++) m.step(x, s * m.dt, null, null);
        near(x[m.oN], 1000 * Math.exp(-600.0 / 300), 1e-9, "free-flow occupancy decays exactly as exp(-t/τ)");
        near(x[m.oC + 0], 1000 - x[m.oN], 1e-9, "exit counter = people who left");
    }

    static void gateCapacity() {
        Venue v = Venue.parse("zone a area=100000 start=0 dwell=86400\nentrance g to=a capacity=2 queue=1000\nexit out from=a width=1 share=0\n");
        Model m = new Model(v);
        double[] x = m.nominal();
        for (int s = 0; s < 30; s++) m.step(x, s * m.dt, null, null);
        near(x[m.oN], 600, 1e-9, "a free gate admits exactly capacity × time");
        near(x[m.oQ], 400, 1e-9, "the rest waits outside");
        double[] y = m.nominal();
        for (int s = 0; s < 30; s++) m.step(y, s * m.dt, new double[]{0.5}, null);
        near(y[m.oN], 150, 1e-9, "a metered gate admits the metered rate");
    }

    static void jamNeverExceeded() {
        Venue v = Venue.parse("zone a area=100 start=0 dwell=86400\nzone b area=100 start=500 dwell=30\nentrance g to=a capacity=50 queue=100000\nlink ab from=a to=b width=20\nexit o from=b width=0.5\n");
        Model m = new Model(v);
        double[] x = m.nominal();
        double maxA = 0, maxB = 0;
        for (int s = 0; s < 2000; s++) {
            m.step(x, s * m.dt, null, null);
            maxA = Math.max(maxA, m.density(x, 0)); maxB = Math.max(maxB, m.density(x, 1));
        }
        check(maxA < Diagram.KMAX && maxB < Diagram.KMAX, "densities stay below jam density under overload");
        check(maxA > 4, "an overloaded zone does fill up (" + maxA + ")");
    }

    static void linearMatchesModel() {
        // wide doors and low densities: the CTM is exactly linear, so the LP's model must match it step for step
        Venue v = Venue.parse("""
                zone a area=50000 start=300 dwell=200
                zone b area=50000 start=100 dwell=400
                entrance g to=a capacity=5 queue=100000
                link ab from=a to=b width=80 share=2
                exit oa from=a width=80 share=1
                exit ob from=b width=80
                """);
        Model m = new Model(v);
        double[] x = m.nominal();
        int steps = 60, bs = 6, blocks = 10;
        double[] u = new double[blocks];
        for (int b = 0; b < blocks; b++) u[b] = 0.5 * b % 3;
        Meter.Scen s = Meter.scenario(m, x, steps, bs);
        double[][] lin = Meter.simulate(m, s, s.n0, u, -1, steps, bs, blocks);
        double[][] meter = new double[steps][1];
        for (int t = 0; t < steps; t++) meter[t][0] = u[t / bs];
        double worst = 0;
        for (int t = 0; t < steps; t++) {
            m.step(x, t * m.dt, meter[t], null);
            for (int z = 0; z < 2; z++) worst = Math.max(worst, Math.abs(lin[t + 1][z] - x[m.oN + z]));
        }
        near(worst, 0, 1e-8, "linear metering model = full model in free flow");
        // superposition: base + Σ responses reproduces the direct run
        double[][] direct = Meter.simulate(m, s, s.n0, u, -1, steps, bs, blocks);
        double w2 = 0;
        for (int t = 1; t <= steps; t++) {
            double sum = s.base[t][0];
            for (int b = 0; b < blocks; b++) { int lag = t - b * bs; if (lag > 0) sum += s.resp[0][lag][0] * u[b]; }
            w2 = Math.max(w2, Math.abs(sum - direct[t][0]));
        }
        near(w2, 0, 1e-8, "superposition of shifted block responses (time invariance)");
    }

    static void positiveSystem() {
        Venue v = example();
        Model m = new Model(v);
        Rng r = new Rng(9);
        boolean ok = true;
        for (int i = 0; i < 30; i++) {
            Meter.Scen s = Meter.scenario(m, m.prior(r), 120, 30);
            for (double[][] g : s.resp) for (double[] t : g) for (double c : t) ok &= c >= -1e-12;
        }
        check(ok, "every response coefficient is non-negative: admitting fewer never raises a density");
    }

    // ------------------------------------------------------------------ filter

    static void enkfMatchesKalman() {
        Venue v = Venue.parse("zone a area=100000 start=1000 dwell=600\ncamera cam zone=a sd=0.05\n");
        Model m = new Model(v);
        int mem = 40000;
        double mu = 1000, sd = 100, y = 1150;
        Rng r = new Rng(11);
        double[][] x = new double[mem][];
        for (int k = 0; k < mem; k++) { x[k] = m.nominal(); x[k][m.oN] = mu + sd * r.normal(); }
        double sm = 0, ss = 0;
        for (double[] xk : x) sm += xk[m.oN];
        sm /= mem;
        for (double[] xk : x) ss += (xk[m.oN] - sm) * (xk[m.oN] - sm);
        double pv = ss / (mem - 1);
        double rr = Enkf.obsVariance(v.sensors.get(0), y);
        Enkf f = new Enkf();
        f.inflation = 1;
        f.analyse(m, x, new Counts.Report(0, new int[]{0}, new double[]{y}), new Rng(12), new ArrayList<>());
        double km = sm + pv / (pv + rr) * (y - sm), kv = pv * rr / (pv + rr);
        double am = 0, av = 0;
        for (double[] xk : x) am += xk[m.oN];
        am /= mem;
        for (double[] xk : x) av += (xk[m.oN] - am) * (xk[m.oN] - am);
        av /= (mem - 1);
        near(am, km, 4 * Math.sqrt(kv / mem) + 0.5, "EnKF mean = Kalman posterior mean");
        near(av / kv, 1, 0.04, "EnKF variance = Kalman posterior variance");
    }

    static void enkfBeatsOpenLoop() {
        Venue v = example();
        Validation.Summary s = Validation.run(v, 6, 100, 1500, 90, false, 21, null);
        check(s.rmseEnkf[0] < s.rmseOpen[0], "assimilating counts lowers density error (" + s.rmseEnkf[0] + " vs " + s.rmseOpen[0] + ")");
        check(s.crpsEnkf[0] < s.crpsOpen[0], "and lowers CRPS");
        check(s.coverEnkf[0] > 0.7, "90% intervals are not overconfident (" + s.coverEnkf[0] + ")");
    }

    static void grossErrorRejected() {
        Venue v = example();
        Model m = new Model(v);
        Twin tw = Twin.simulate(m, 5, 1800, 60, 0);
        Enkf.Run run = new Enkf().run(m, tw.reports, 200, tw.until, 5, true, null);
        check(run.rejected.size() >= 5, "a counter reading 4x too high is caught by the quality check (" + run.rejected.size() + ")");
        boolean allNorth = run.rejected.stream().allMatch(s -> s.contains("c-north"));
        check(allNorth, "only the faulty counter is rejected");
        Twin clean = Twin.simulate(m, 5, 1800, 60, -1);
        Enkf.Run ok = new Enkf().run(m, clean.reports, 200, clean.until, 5, true, null);
        check(ok.rejected.size() <= 1, "clean data passes the quality check");
    }

    // ------------------------------------------------------------------ optimisation

    static void simplexVersusBruteForce() {
        Random rnd = new Random(1);
        int agree = 0, total = 400;
        for (int t = 0; t < total; t++) {
            int n = 2 + rnd.nextInt(3), mm = 2 + rnd.nextInt(5);
            double[][] a = new double[mm][n];
            double[] b = new double[mm], c = new double[n];
            for (int i = 0; i < mm; i++) { for (int j = 0; j < n; j++) a[i][j] = rnd.nextInt(7) - 1; b[i] = rnd.nextInt(10); }
            for (int j = 0; j < n; j++) { c[j] = rnd.nextInt(7) - 2; a[rnd.nextInt(mm)][j] = 1 + rnd.nextInt(3); }
            // make it bounded: add a box row
            double[][] a2 = Arrays.copyOf(a, mm + 1);
            a2[mm] = new double[n];
            Arrays.fill(a2[mm], 1);
            double[] b2 = Arrays.copyOf(b, mm + 1);
            b2[mm] = 20;
            Simplex.Result r = Simplex.maximise(c, a2, b2);
            double bf = Simplex.bruteForce(c, a2, b2);
            if (r.status() == Simplex.Status.OPTIMAL && Math.abs(r.value() - bf) < 1e-7) agree++;
            else System.out.println("  simplex " + Simplex.describe(r) + " brute " + bf);
        }
        check(agree == total, "simplex = vertex enumeration on " + agree + "/" + total + " random LPs");
    }

    static void simplexEdgeCases() {
        Simplex.Result u = Simplex.maximise(new double[]{1, 1}, new double[][]{{1, -1}}, new double[]{1});
        check(u.status() == Simplex.Status.UNBOUNDED, "unbounded LP detected");
        Simplex.Result z = Simplex.maximise(new double[]{1, 1}, new double[][]{{1, 1}, {1, 0}, {0, 1}}, new double[]{0, 0, 0});
        near(z.value(), 0, 1e-12, "fully degenerate LP terminates at 0");
        // Beale's classic cycling example (Chvátal 1983) terminates thanks to the Bland fallback
        Simplex.Result be = Simplex.maximise(new double[]{0.75, -20, 0.5, -6},
                new double[][]{{0.25, -8, -1, 9}, {0.5, -12, -0.5, 3}, {0, 0, 1, 0}}, new double[]{0, 0, 1});
        near(be.value(), 1.25, 1e-9, "Beale's cycling example solved");
        refused(() -> Simplex.maximise(new double[]{1}, new double[][]{{1}}, new double[]{-1}), "negative right-hand side");
    }

    static void meterPlan() {
        Venue v = example();
        Model m = new Model(v);
        Twin tw = Twin.simulate(m, 2, 1200, 60, -1);
        Enkf.Run run = new Enkf().run(m, tw.reports, 300, tw.until, 1, true, null);
        Meter.Plan p = Meter.plan(m, run.members, run.endTime, 180, 30, 0.1, 3, null);
        boolean caps = true;
        for (int g = 0; g < m.ng; g++) for (int b = 0; b < p.blocks; b++) {
            double u = p.blockRate[g * p.blocks + b];
            caps &= u >= -1e-9 && u <= v.entrances.get(g).capacity() + 1e-9;
        }
        check(caps, "planned rates within [0, capacity]");
        check(p.pOverPlan <= p.pOverOpen, "metering never raises held-out risk");
        check(p.pOverOpen > 0.3 && p.pOverPlan <= 0.1, "example: risk cut from " + p.pOverOpen + " to " + p.pOverPlan);
        check(p.admittedPlan <= p.admittedOpen + 1e-6, "metering admits no more than open gates");
        // every design scenario satisfies the linear constraints at the solution
        double lim = (1 - p.backoff) * v.limit, worst = -1;
        for (int k = 0; k < run.members.length; k += 2) {
            Meter.Scen s = Meter.scenario(m, run.members[k], 180, 30);
            boolean hopeless = false;
            for (int t = 1; t <= 180; t++) for (int z = 0; z < m.nz; z++) hopeless |= s.base[t][z] > v.limit * s.area[z];
            if (hopeless) continue;
            double[][] tr = Meter.simulate(m, s, s.n0, p.blockRate, -1, 180, 30, p.blocks);
            for (int t = 1; t <= 180; t++) for (int z = 0; z < m.nz; z++) worst = Math.max(worst, tr[t][z] / s.area[z] - lim);
        }
        check(worst <= 1e-6, "all design scenarios feasible for the linear model (max excess " + worst + ")");
        near(Stats.scenarioEpsilon(p.designScenarios - p.unavoidable, m.ng * p.blocks, 1e-3), p.epsGuarantee, 1e-12, "guarantee reported");
    }

    // ------------------------------------------------------------------ statistics

    static void stats() {
        Random rnd = new Random(4);
        for (int t = 0; t < 20; t++) {
            double[] e = new double[1 + rnd.nextInt(30)];
            for (int i = 0; i < e.length; i++) e[i] = rnd.nextGaussian();
            double y = rnd.nextGaussian();
            double a = 0, b = 0;
            for (double x : e) a += Math.abs(x - y);
            for (double x : e) for (double z : e) b += Math.abs(x - z);
            double brute = a / e.length - 0.5 * b / ((double) e.length * e.length);
            near(Stats.crps(e, y), brute, 1e-12, "CRPS sorted formula = pairwise definition");
        }
        near(Stats.lnGamma(10), Math.log(362880), 1e-12, "lnΓ(10) = ln 9!");
        near(Stats.lnGamma(0.5), Math.log(Math.sqrt(Math.PI)), 1e-13, "lnΓ(1/2)");
        near(Stats.betaInc(3, 3, 0.5), 0.5, 1e-14, "I_0.5(a,a) = 1/2");
        near(Stats.betaInc(1, 1, 0.3), 0.3, 1e-14, "I_x(1,1) = x");
        near(Stats.betaInc(4, 1, 0.7), Math.pow(0.7, 4), 1e-14, "I_x(a,1) = x^a");
        near(Stats.clopperPearsonUpper(0, 50, 0.95), 1 - Math.pow(0.05, 1.0 / 50), 1e-12, "Clopper-Pearson with no events");
        // exact binomial tail for small n
        for (int n = 1; n < 12; n++) for (int k = 0; k <= n + 1; k++) {
            double p = 0.37, s = 0;
            for (int i = 0; i < Math.min(k, n + 1); i++) s += binom(n, i) * Math.pow(p, i) * Math.pow(1 - p, n - i);
            near(Stats.binomLowerTail(n, k, p), s, 1e-12, "binomial tail n=" + n + " k=" + k);
        }
        double e1 = Stats.scenarioEpsilon(150, 12, 1e-3), e2 = Stats.scenarioEpsilon(600, 12, 1e-3);
        check(e2 < e1 && e1 < 0.25, "scenario bound shrinks with more scenarios");
        near(Stats.binomLowerTail(150, 12, e1), 1e-3, 1e-5, "scenario bound solves its equation");
        near(Stats.quantileSorted(new double[]{1, 2, 3, 4}, 0.5), 2.5, 1e-15, "type-7 median");
    }

    static double binom(int n, int k) {
        double r = 1;
        for (int i = 1; i <= k; i++) r = r * (n - k + i) / i;
        return r;
    }

    // ------------------------------------------------------------------ egress and sensors

    static void egressClosedForm() {
        Venue v = Venue.parse("zone a area=100000 start=1000 dwell=600\nexit o from=a width=2 length=10\n");
        int[] next = new int[1];
        double[] dist = Egress.distances(v, next);
        double t = Egress.clear(v, new double[]{1000}, next, dist, 5);
        near(t, 1000 / (2 * Diagram.sfpeMaxFlow()), 1e-9, "one room, one door: N / (w · Fs,max)");
        Venue two = Venue.parse("zone a area=1000 start=0\nzone b area=1000 start=0\nlink ab from=a to=b width=1 length=20\nexit o from=b width=10 length=5\n");
        next = new int[2];
        dist = Egress.distances(two, next);
        double t2 = Egress.clear(two, new double[]{500, 0}, next, dist, 1);
        near(t2, 500 / Diagram.sfpeMaxFlow() + 1, 1.5, "the narrow inner door governs (plus one step to cross the next zone)");
        Venue trapped = Venue.parse("zone a area=100 start=10\nzone b area=100 start=0\nexit o from=b width=1\n");
        next = new int[2];
        dist = Egress.distances(trapped, next);
        check(Double.isInfinite(Egress.clear(trapped, new double[]{10, 0}, next, dist, 1)), "no route out = trapped");
        check(trapped.warnings().stream().anyMatch(w -> w.contains("no route")), "and the venue check warns about it");
    }

    static void dijkstraVersusFloyd() {
        Random rnd = new Random(8);
        for (int t = 0; t < 40; t++) {
            int nz = 2 + rnd.nextInt(7);
            StringBuilder b = new StringBuilder();
            for (int z = 0; z < nz; z++) b.append("zone z").append(z).append(" area=100\n");
            int id = 0;
            for (int i = 0; i < nz * 2; i++) {
                int a = rnd.nextInt(nz), c = rnd.nextInt(nz);
                if (a != c) b.append(String.format(Locale.ROOT, "link l%d from=z%d to=z%d width=2 length=%d%n", id++, a, c, 1 + rnd.nextInt(50)));
            }
            b.append(String.format(Locale.ROOT, "exit e0 from=z%d width=2 length=%d%n", rnd.nextInt(nz), 1 + rnd.nextInt(9)));
            Venue v = Venue.parse(b.toString());
            int[] next = new int[nz];
            double[] d = Egress.distances(v, next);
            double[][] fw = new double[nz + 1][nz + 1];
            for (double[] r : fw) Arrays.fill(r, Double.POSITIVE_INFINITY);
            for (int i = 0; i <= nz; i++) fw[i][i] = 0;
            for (Venue.Link l : v.links) { int to = l.isExit() ? nz : l.to(); fw[l.from()][to] = Math.min(fw[l.from()][to], l.length()); }
            for (int k = 0; k <= nz; k++) for (int i = 0; i <= nz; i++) for (int j = 0; j <= nz; j++) fw[i][j] = Math.min(fw[i][j], fw[i][k] + fw[k][j]);
            boolean ok = true;
            for (int z = 0; z < nz; z++) ok &= (Double.isInfinite(d[z]) && Double.isInfinite(fw[z][nz])) || Math.abs(d[z] - fw[z][nz]) < 1e-9;
            check(ok, "Dijkstra distances = Floyd-Warshall, graph " + t);
        }
    }

    static void sensorsExhaustive() {
        Venue v = example();
        Model m = new Model(v);
        Twin tw = Twin.simulate(m, 2, 1200, 60, -1);
        Enkf.Run run = new Enkf().run(m, tw.reports, 200, tw.until, 1, true, null);
        List<Sensors.Choice> best = Sensors.best(m, run.members, run.endTime, 30, 180, 1, 2, 4, null);
        check(best.size() == 2 && best.get(1).varianceReduction() >= best.get(0).varianceReduction() - 1e-9, "two sensors never worse than one");
        check(best.get(0).fraction() >= 0 && best.get(1).fraction() <= 1 + 1e-9, "variance cut within [0, 1]");
        // single-sensor formula: c² / (var h + R)
        double[] cz = {2.0}, rr = {1.0};
        double[][] chh = {{3.0}};
        near(Sensors.reduction(new int[]{0}, cz, chh, rr), 4.0 / 4.0, 1e-12, "one-sensor variance reduction c²/(σ²+R)");
    }

    // ------------------------------------------------------------------ hostile input

    static void venueHostile() {
        String ok = "zone a area=100 start=10\nexit o from=a width=1\n";
        check(Venue.parse(ok).nz() == 1, "minimal venue parses");
        String[] bad = {
            "", "zone a area=NaN", "zone a area=1e999", "zone a area=0x10", "zone a area=-5", "zone a area=5",
            "zone 1a area=100", "zone a area=100\nzone a area=100", "zone a area=100 colour=red",
            "zone a area=100 area=200", "frobnicate x", "zone a area=100\nlink l from=a to=a width=1",
            "zone a area=100\nlink l from=a to=b width=1", "zone a area=100\ncounter c on=nothing",
            "zone a area=100\ncamera c zone=a\ncamera d zone=a", "zone a area=100 label=\"unclosed",
            "zone a area=100\narrive ghost 0:1", "zone a area=100\nentrance g to=a capacity=1\narrive g 10:1 5:1",
            "zone a area=100\nentrance g to=a capacity=1\narrive g 10", "zone a area=100\u0007",
            "zone " + "a".repeat(40) + " area=100", "step 0.5\nzone a area=100", "limit 9\nzone a area=100",
            "zone a area=100 start=1000", "venue x y\nzone a area=100", "zone a area=" + "1".repeat(40),
        };
        for (String s : bad) refused(() -> Venue.parse(s), "hostile venue: " + Venue.shorten(s.replace('\n', '|')));
        StringBuilder many = new StringBuilder();
        for (int i = 0; i < 70; i++) many.append("zone z").append(i).append(" area=100\n");
        refused(() -> Venue.parse(many.toString()), "more than 64 zones");
        refused(() -> Venue.parse("zone a area=100 label=\"" + "x".repeat(1200) + "\""), "line too long");
        Venue l = Venue.parse("zone a area=100 label=\"<script>alert(1)</script> # not a comment\"\n");
        check(l.zones.get(0).label().contains("<script>") && l.zones.get(0).label().contains("#"), "labels keep text (escaped later) and # inside quotes");
        check(!HtmlReport.esc(l.zones.get(0).label()).contains("<"), "labels are escaped for HTML");
    }

    static void venueFuzz() {
        Random rnd = new Random(77);
        String base = Bench.VENUE;
        int other = 0;
        for (int t = 0; t < 3000; t++) {
            String s;
            if (t % 3 == 0) {
                byte[] b = new byte[rnd.nextInt(300)];
                rnd.nextBytes(b);
                s = new String(b, StandardCharsets.ISO_8859_1);
            } else {
                char[] c = base.toCharArray();
                for (int k = 0; k < 1 + rnd.nextInt(6); k++) c[rnd.nextInt(c.length)] = (char) (32 + rnd.nextInt(95));
                s = new String(c);
            }
            try {
                Venue v = Venue.parse(s);
                Model m = new Model(v);
                double[] x = m.prior(new Rng(t));
                for (int k = 0; k < 20; k++) m.step(x, k * m.dt, null, new Rng(k));
                v.warnings();
            } catch (IllegalArgumentException e) {
                if (e.getMessage() == null) other++;
            } catch (RuntimeException e) {
                other++;
                System.out.println("  fuzz: " + e + " on " + Venue.shorten(s));
            }
        }
        check(other == 0, "3000 fuzzed venues: either parse and run, or a clear refusal");
    }

    static void countsHostile() {
        Venue v = example();
        check(Counts.parse("time,sensor,value\n60,c-north,10\n60,cam-front,300\n120,c-north,12\n", v).size() == 2, "counts group by time");
        String[] bad = {"60,c-north", "60,ghost,1", "120,c-north,1\n60,c-north,1", "60,c-north,1\n60,c-north,2",
            "60,c-north,-1", "60,c-north,NaN", "1e9,c-north,1", "60,c-north,1e99", "x,c-north,1"};
        for (String s : bad) refused(() -> Counts.parse(s, v), "hostile counts: " + s.replace('\n', '|'));
        Random rnd = new Random(5);
        int other = 0;
        for (int t = 0; t < 2000; t++) {
            byte[] b = new byte[rnd.nextInt(200)];
            String alpha = "0123456789,.\nc-northcam-front e+-";
            for (int i = 0; i < b.length; i++) b[i] = (byte) alpha.charAt(rnd.nextInt(alpha.length()));
            try { Counts.parse(new String(b, StandardCharsets.US_ASCII), v); }
            catch (IllegalArgumentException e) { if (e.getMessage() == null) other++; }
            catch (RuntimeException e) { other++; }
        }
        check(other == 0, "fuzzed counts files are refused cleanly");
    }

    static void safeFiles() throws IOException {
        Path good = tmp.resolve("v.venue");
        Files.writeString(good, Bench.VENUE);
        check(Venue.load(good).nz() == 6, "regular file loads");
        Path link = tmp.resolve("link.venue");
        try {
            Files.createSymbolicLink(link, good);
            refused(() -> { try { Venue.load(link); } catch (IOException e) { throw new RuntimeException(e); } }, "symlink refused");
        } catch (UnsupportedOperationException | IOException e) {
            check(true, "symlinks unsupported here");
        }
        refused(() -> { try { Venue.load(tmp); } catch (IOException e) { throw new RuntimeException(e); } }, "directory refused");
        Path big = tmp.resolve("big.venue");
        Files.write(big, new byte[(int) Venue.MAX_BYTES + 10]);
        refused(() -> { try { Venue.load(big); } catch (IOException e) { throw new RuntimeException(e); } }, "oversized file refused");
        Path bin = tmp.resolve("bin.venue");
        Files.write(bin, new byte[]{'z', 'o', 'n', 'e', ' ', (byte) 0xC3, (byte) 0x28});
        refused(() -> { try { Venue.load(bin); } catch (IOException e) { throw new RuntimeException(e); } }, "invalid UTF-8 refused");
        refused(() -> { try { SafeFiles.writeText(tmp, "x"); } catch (IOException e) { throw new RuntimeException(e); } }, "writing over a directory refused");
    }

    // ------------------------------------------------------------------ command line and report

    static String cmd(String... a) throws IOException {
        StringBuilder sb = new StringBuilder();
        int code = Main.run(a, sb::append);
        check(code == 0, "exit code 0 for " + String.join(" ", a));
        return sb.toString();
    }

    static void cli() throws IOException {
        Path v = tmp.resolve("fest.venue"), c = tmp.resolve("counts.csv");
        Files.writeString(v, Bench.VENUE);
        String sim = cmd("simulate", v.toString(), "--out", c.toString(), "--until", "1200", "--seed", "2");
        check(sim.contains("true peak") && Files.size(c) > 100, "simulate writes counts");
        check(cmd("check", v.toString()).contains("Hand egress"), "check prints the hand calculation");
        check(cmd("nowcast", v.toString(), c.toString(), "--members", "100").contains("90% interval"), "nowcast table");
        check(cmd("forecast", v.toString(), c.toString(), "--members", "100").contains("P(over limit)"), "forecast table");
        check(cmd("meter", v.toString(), c.toString(), "--members", "100").contains("Held-out check"), "meter plan");
        check(cmd("egress", v.toString(), c.toString(), "--members", "100").contains("hand calculation"), "egress summary");
        check(cmd("sensors", v.toString(), c.toString(), "--members", "100", "--k", "2").contains("variance cut"), "sensor ranking");
        check(cmd("validate", v.toString(), "--runs", "2", "--members", "40", "--until", "900", "--horizon", "300").contains("Brier"), "validate");
        String[][] bad = {{"nowcast", v.toString()}, {"frob", v.toString(), c.toString()}, {"nowcast", v.toString(), c.toString(), "--members", "5"},
            {"nowcast", v.toString(), c.toString(), "--evil", "1"}, {"forecast", v.toString(), c.toString(), "--horizon", "1e9"},
            {"simulate", v.toString()}, {"nowcast", v.toString(), c.toString(), "--members"}};
        for (String[] a : bad) refused(() -> { try { Main.run(a, s -> { }); } catch (IOException e) { throw new RuntimeException(e); } }, "bad command line " + String.join(" ", a));
        try { Main.run(new String[]{"nowcast", v.toString(), c.toString(), "--budget", "1", "--members", "5000", "--at", "86000"}, s -> { }); check(false, "budget"); }
        catch (IllegalStateException e) { check(e.getMessage().contains("budget"), "wall-clock budget stops runaway runs"); }
    }

    static void html() throws IOException {
        Path v = tmp.resolve("fest.venue"), c = tmp.resolve("counts.csv"), o = tmp.resolve("r.html");
        Files.writeString(v, Bench.VENUE.replace("venue \"Bench Festival\"", "venue \"<img src=x onerror=alert(1)>\""));
        cmd("report", v.toString(), c.toString(), "--out", o.toString(), "--members", "100");
        String h = Files.readString(o);
        check(!h.contains("<script") && !h.contains("<img"), "report has no scripts and the venue name is escaped");
        check(!h.contains(" style=\""), "no inline style attributes (the CSP would block them)");
        int a = h.indexOf("<style>") + 7, b = h.indexOf("</style>");
        check(h.contains("style-src 'sha256-" + HtmlReport.sha256b64(h.substring(a, b)) + "'"), "CSP pins the hash of the one style block");
        check(h.contains("default-src 'none'"), "CSP denies everything else");
        String strip = Render.strip(example(), Forecast.run(new Model(example()), new double[][]{new Model(example()).nominal(), new Model(example()).nominal()}, 0, 30, null, 1, null), 20);
        check(strip.lines().count() == 8, "text risk strip has a row per zone");
    }

    static void determinism() throws IOException {
        Path v = tmp.resolve("fest.venue"), c = tmp.resolve("counts.csv");
        Files.writeString(v, Bench.VENUE);
        String a = cmd("forecast", v.toString(), c.toString(), "--members", "80", "--seed", "4");
        String b = cmd("forecast", v.toString(), c.toString(), "--members", "80", "--seed", "4");
        check(a.equals(b), "same seed, same forecast");
    }
}
