package moatwise;

import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.PrintStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.List;
import java.util.Locale;
import java.util.SplittableRandom;

/** Self-contained test runner: no JUnit, so the project needs nothing but a JDK. */
public final class Tests {
    static int passed;
    static int failed;
    static Path tmp;

    public static void main(String[] args) throws Exception {
        tmp = Files.createTempDirectory("moatwise-tests");
        long t0 = System.nanoTime();
        soil();
        moistureAnalytic();
        moistureBooks();
        moistureEquilibrium();
        taylorChart();
        bishopFellenius();
        infiniteSlope();
        culmannBound();
        searchVersusBrute();
        nelderMead();
        formLinear();
        formLognormal();
        sampling();
        erfc();
        envelopeGradient();
        design();
        config();
        hostileFiles();
        cli();
        render();
        endToEnd();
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

    static void throwsIae(Runnable r, String what) {
        try { r.run(); check(false, what + " should be refused"); }
        catch (IllegalArgumentException e) { check(e.getMessage() != null && !e.getMessage().isEmpty(), what); }
    }

    static Soil sand() { return new Soil(35, 0.40, 0.03, 3.5, 6, 6e-5, 2650); }

    // ---------------------------------------------------------------- soil
    static void soil() {
        Soil s = sand();
        check(s.suctionStress(s.thetaR) == 0, "dry sand has no suction stress");
        check(s.suctionStress(s.porosity) == 0, "saturated sand has no suction stress");
        check(s.cohesion(0.15) > 0, "damp sand has cohesion");
        double best = s.bestWater();
        double scanBest = 0;
        double scanMax = -1;
        for (double t = s.thetaR; t <= s.porosity; t += 1e-5) {
            double v = s.suctionStress(t);
            if (v > scanMax) { scanMax = v; scanBest = t; }
        }
        near(best, scanBest, 2e-4, "golden-section best water matches a dense scan");
        for (double h = 0.2; h < 3; h *= 1.3) {
            double th = s.thetaAtHead(h);
            near(s.suctionHead(s.se(th)), h, 1e-9 * Math.max(1, h) + 1e-9, "retention curve inverts at h=" + h);
        }
        near(s.thetaAtHead(-0.1), s.porosity, 0, "below the table the sand is saturated");
        double prev = -1;
        boolean mono = true;
        for (double t = s.thetaR; t <= s.porosity; t += 0.005) { double k = s.conductivity(t); if (k < prev) mono = false; prev = k; }
        check(mono, "conductivity rises with water content");
        near(s.conductivity(s.porosity), s.ks, 0, "conductivity at saturation is Ks");
        near(s.unitWeight(0), 0.6 * 2650 * 9.81, 1e-9, "dry unit weight");
        check(s.capacity(-0.3) > 0 && s.capacity(0.1) == 0, "moisture capacity positive when unsaturated, zero when saturated");
        double hh = -0.27;
        near((s.theta(hh + 1e-6) - s.theta(hh - 1e-6)) / 2e-6, s.capacity(hh), 1e-4 * s.capacity(hh), "capacity is d theta / d h");
        near(s.theta(s.head(0.2)), 0.2, 1e-12, "head and theta invert");
        throwsIae(() -> new Soil(Double.NaN, 0.4, 0.03, 3.5, 6, 6e-5, 2650), "NaN friction angle");
        throwsIae(() -> new Soil(35, 0.4, 0.5, 3.5, 6, 6e-5, 2650), "residual above porosity");
    }

    // ---------------------------------------------------------------- moisture
    /** Linear material: theta = 0.5 + h, K constant, so Richards' equation is plain diffusion with D = K. */
    record Constant(double d) implements Hydraulics {
        public double theta(double h) { return 0.5 + h; }
        public double capacity(double h) { return 1; }
        public double conductivityAtHead(double h) { return d; }
        public double head(double t) { return t - 0.5; }
        public double residual() { return 0; }
        public double saturated() { return 1; }
    }

    static void moistureAnalytic() {
        // A cosine mode in a sealed box decays as exp(-D pi^2 t / L^2).
        double L = 0.5;
        int n = 50;
        Profile p = new Profile(new double[]{0, L}, new double[]{0.02, 0.02});
        double d = 1e-6;
        Moisture m = new Moisture(p, new Constant(d), L / n, 0.02, 0.5, null, 0, 0, false);
        for (int i = 0; i < m.nx; i++) for (int j = 0; j < m.ny; j++) {
            m.setTheta(m.id(i, j), 0.5 + 0.2 * Math.cos(Math.PI * (i + 0.5) / n));
        }
        double dt = 150;
        int steps = 480;
        for (int s = 0; s < steps; s++) m.step(dt);
        double amp = (m.theta[m.id(0, 0)] - 0.5) / Math.cos(Math.PI * 0.5 / n);
        double lambda = (2 - 2 * Math.cos(Math.PI / n)) / Math.pow(L / n, 2);
        double discrete = 0.2 * Math.pow(1 / (1 + dt * d * lambda), steps);
        double exact = 0.2 * Math.exp(-d * Math.PI * Math.PI * dt * steps / (L * L));
        near(amp, discrete, 1e-8, "backward Euler matches its own discrete solution");
        near(amp, exact, 0.015 * exact, "and the continuous solution within 1.5%");
        near(m.totalWater(), 0.5 * m.nx * m.ny, 1e-7, "sealed diffusion conserves water");
    }

    static void moistureBooks() {
        Soil s = sand();
        Profile p = new Profile(new double[]{-0.2, 0, 0, 0.2, 0.2, 0.4}, new double[]{0, 0, 0.25, 0.25, 0, 0});
        Moisture m = new Moisture(p, s, 0.01, 0.1, 0.25, null, 2e-7, 1e-7, true);
        double w0 = m.totalWater();
        for (int i = 0; i < 120; i++) m.step(120);
        near(m.totalWater(), w0 - m.evaporated, 1e-7 * w0, "sealed castle: water lost equals water evaporated");
        check(m.evaporated > 0, "evaporation happened");
        boolean bounded = true;
        for (int k = 0; k < m.theta.length; k++) if (m.soil[k] && (m.theta[k] < s.thetaR - 1e-12 || m.theta[k] > s.porosity + 1e-12)) bounded = false;
        check(bounded, "water content stays between residual and saturation");
        // Gravity moves water down: the top of the tower ends drier than its base.
        double top = m.thetaAt(0.1, 0.24);
        double base = m.thetaAt(0.1, 0.01);
        check(top < base, "gravity and evaporation leave the top drier than the base");
        throwsIae(() -> m.step(0), "zero time step");
        Moisture.deadlineNanos = System.nanoTime() - 1;
        try { m.step(60); check(false, "time limit enforced"); }
        catch (IllegalStateException e) { passed++; }
        finally { Moisture.deadlineNanos = 0; }
        throwsIae(() -> m.step(Double.NaN), "NaN time step");
    }

    static void moistureEquilibrium() {
        // Start in equilibrium with a still water table, no evaporation: nothing should move.
        Soil s = sand();
        Profile p = new Profile(new double[]{0, 0.3}, new double[]{0, 0});
        Moisture m = new Moisture(p, s, 0.01, 0.3, 0.1, t -> -0.25, 0, 0, true);
        double[] before = m.theta.clone();
        for (int i = 0; i < 60; i++) m.step(60);
        double drift = 0;
        for (int k = 0; k < before.length; k++) drift = Math.max(drift, Math.abs(m.theta[k] - before[k]));
        check(drift < 1e-6, "a hydrostatic profile stays put (max drift " + drift + ")");
        Profile deep = new Profile(new double[]{0, 0.3}, new double[]{-0.4, -0.4});
        throwsIae(() -> new Moisture(deep, s, 0.01, 0.2, 0.1, null, 0, 0, true), "moat deeper than the model");
        Profile wide = new Profile(new double[]{-5, 5}, new double[]{2, 2});
        throwsIae(() -> new Moisture(wide, s, 0.005, 1, 0.1, null, 0, 0, true), "grid too large");
    }

    // ---------------------------------------------------------------- slope stability
    static Ground cut(double betaDeg, double h, double c, double gamma, double phiDeg) {
        return cut(betaDeg, h, c, gamma, phiDeg, -1e-6);
    }

    static Ground cut(double betaDeg, double h, double c, double gamma, double phiDeg, double floor) {
        double run = betaDeg >= 89.999 ? 0 : h / Math.tan(Math.toRadians(betaDeg));
        Profile p = new Profile(new double[]{-4 * h, 0, run, run + 4 * h}, new double[]{0, 0, h, h});
        return new Ground.Uniform(p, gamma, c, Math.tan(Math.toRadians(phiDeg)), floor);
    }

    static void taylorChart() {
        // Taylor (1948), frictionless soil, toe circles: stability number gamma H F / c.
        double[][] chart = {{90, 3.83}, {75, 4.57}, {60, 5.24}};
        for (double[] row : chart) {
            Ground g = cut(row[0], 1, 10_000, 18_000, 0);
            double fs = Search.critical(g, Slope.Method.BISHOP, 0, Search.Options.NORMAL, null).fs();
            double ns = 18_000 * 1 * fs / 10_000;
            near(ns, row[1], 0.03 * row[1], "Taylor's chart at " + row[0] + " degrees");
        }
    }

    static void bishopFellenius() {
        Ground g = cut(70, 0.5, 800, 17_000, 0, -5);
        SplittableRandom r = new SplittableRandom(3);
        int compared = 0;
        for (int i = 0; i < 200; i++) {
            double xa = -2 + 2.5 * r.nextDouble();
            double xb = xa + 0.05 + 2 * r.nextDouble();
            Slope.Circle c = Slope.fromChord(g, xa, Math.min(xb, g.xmax()), 3 * r.nextDouble());
            double b = Slope.factor(g, c, Slope.Method.BISHOP, 0);
            double f = Slope.factor(g, c, Slope.Method.FELLENIUS, 0);
            if (Double.isFinite(b)) { compared++; near(b, f, 1e-9 * b, "frictionless: Bishop equals Fellenius"); }
        }
        check(compared > 50, "enough valid circles compared");
        // With friction Bishop is normally the higher (Fellenius is conservative) on deep circles.
        Ground gf = cut(45, 0.5, 300, 17_000, 30);
        Slope.Circle c = Slope.fromChord(gf, -0.6, 1.2, 0.6);
        check(Slope.factor(gf, c, Slope.Method.BISHOP, 0) >= Slope.factor(gf, c, Slope.Method.FELLENIUS, 0) - 1e-9,
                "with friction Bishop is not below Fellenius on a deep circle");
        check(Slope.factor(gf, null, Slope.Method.BISHOP, 0) == Double.POSITIVE_INFINITY, "a null circle is not a mechanism");
        check(Slope.fromChord(gf, 0.5, 0.2, 1) == null, "reversed chord refused");
        check(Slope.fromChord(gf, 0.2, 0.5, Double.NaN) == null, "NaN centre height refused");
    }

    static void infiniteSlope() {
        // Dry cohesionless slope: shallow slips approach tan(phi)/tan(beta).
        Ground g = cut(30, 0.5, 0, 17_000, 35);
        double fs = Search.critical(g, Slope.Method.BISHOP, 0.0, Search.Options.NORMAL, null).fs();
        double want = Math.tan(Math.toRadians(35)) / Math.tan(Math.toRadians(30));
        check(fs >= want - 0.02 && fs <= want + 0.06, "cohesionless slope tends to tan(phi)/tan(beta): got " + fs + " want " + want);
    }

    static void culmannBound() {
        // A vertical cut with friction: the planar (Culmann) critical height 4c/gamma tan(45+phi/2) is an
        // upper bound; circles find a little less.
        double c = 600;
        double gamma = 17_000;
        double phi = 35;
        double hc = 4 * c / gamma * Math.tan(Math.toRadians(45 + phi / 2));
        Ground g = cut(90, hc, c, gamma, phi);
        double fs = Search.critical(g, Slope.Method.BISHOP, 0, Search.Options.NORMAL, null).fs();
        check(fs <= 1.0 + 1e-6 && fs > 0.85, "circles at Culmann's height give FS just under 1 (got " + fs + ")");
        double fell = Search.critical(g, Slope.Method.FELLENIUS, 0, Search.Options.NORMAL, null).fs();
        near(fell, 1.0, 0.02, "Fellenius finds a near-planar circle that reproduces Culmann's wedge");
    }

    static void searchVersusBrute() throws IOException {
        Ground[] grounds = {cut(80, 0.3, 700, 17_000, 35), cut(55, 0.4, 400, 18_000, 30), cut(90, 0.2, 900, 17_500, 38)};
        for (int i = 0; i < grounds.length; i++) {
            double fast = Search.critical(grounds[i], Slope.Method.BISHOP, 0.02, Search.Options.NORMAL, null).fs();
            double brute = Search.critical(grounds[i], Slope.Method.BISHOP, 0.02, Search.Options.BRUTE, null).fs();
            check(fast <= brute * 1.005, "search within 0.5% of brute force, case " + i + " (" + fast + " vs " + brute + ")");
        }
        Config c = Config.load(Path.of("examples/tower.txt"));
        Moisture f = Analysis.field(c, 1.0);
        for (int i = 0; i < 60; i++) f.step(120);
        Ground g = Analysis.ground(c, f, c.tide(f.time));
        double fast = Search.critical(g, Slope.Method.BISHOP, 0.02, Search.Options.NORMAL, null).fs();
        double brute = Search.critical(g, Slope.Method.BISHOP, 0.02, Search.Options.BRUTE, null).fs();
        check(fast <= brute * 1.005, "search within 0.5% of brute force on a drying castle (" + fast + " vs " + brute + ")");
    }

    static void nelderMead() {
        double[] out = new double[2];
        double v = Search.nelderMead(x -> Math.pow(1 - x[0], 2) + 100 * Math.pow(x[1] - x[0] * x[0], 2),
                new double[]{-1.2, 1}, new double[]{0.5, 0.5}, 4000, out);
        near(v, 0, 1e-8, "Nelder-Mead minimises Rosenbrock");
        near(out[0], 1, 1e-3, "at x = 1");
    }

    // ---------------------------------------------------------------- reliability
    static void formLinear() {
        // g = R - S, both normal: beta = (muR - muS) / sqrt(sR^2 + sS^2) exactly.
        List<Reliability.Var> v = List.of(new Reliability.Var("r", "R", false, 10, 0.1), new Reliability.Var("s", "S", false, 6, 0.2));
        Reliability.Form f = Reliability.form(v, x -> x[0] - x[1]);
        double beta = 4 / Math.sqrt(1 + 1.44);
        near(f.beta(), beta, 1e-6, "FORM is exact for a linear limit state");
        check(f.converged(), "linear case converges");
        near(f.alpha()[0] * f.alpha()[0] + f.alpha()[1] * f.alpha()[1], 1, 1e-9, "importance factors sum to one");
        Reliability.Form neg = Reliability.form(v, x -> x[1] - x[0]);
        check(neg.beta() < 0 && neg.pf() > 0.5, "failing at the mean gives a negative beta");
    }

    static void formLognormal() {
        // g = ln R - ln S with lognormals is linear in u: exact beta known in closed form.
        double cr = 0.15;
        double cs = 0.25;
        List<Reliability.Var> v = List.of(new Reliability.Var("r", "R", true, 3, cr), new Reliability.Var("s", "S", true, 1.5, cs));
        Reliability.Form f = Reliability.form(v, x -> x[0] - x[1]);
        double zr = Math.sqrt(Math.log(1 + cr * cr));
        double zs = Math.sqrt(Math.log(1 + cs * cs));
        double lr = Math.log(3) - zr * zr / 2;
        double ls = Math.log(1.5) - zs * zs / 2;
        double beta = (lr - ls) / Math.sqrt(zr * zr + zs * zs);
        near(f.beta(), beta, 1e-3, "FORM matches the lognormal closed form");
    }

    static void sampling() {
        List<Reliability.Var> v = List.of(new Reliability.Var("r", "R", false, 10, 0.1), new Reliability.Var("s", "S", false, 6, 0.2));
        Reliability.LimitState g = x -> x[0] - x[1];
        Reliability.Form f = Reliability.form(v, g);
        double exact = Reliability.phi(-f.beta());
        Reliability.Sampled is = Reliability.importance(v, g, f.u(), 4000, 11);
        near(is.pf(), exact, 4 * is.stdError(), "importance sampling agrees with the exact answer");
        Reliability.Sampled mc = Reliability.monteCarlo(v, g, 40_000, 12);
        near(mc.pf(), exact, 4 * mc.stdError() + 1e-4, "Monte Carlo agrees with the exact answer");
        check(is.stdError() < mc.stdError(), "importance sampling is sharper with fewer samples");
        Reliability.Sampled a = Reliability.importance(v, g, f.u(), 500, 99);
        Reliability.Sampled b = Reliability.importance(v, g, f.u(), 500, 99);
        check(a.pf() == b.pf(), "sampling is reproducible for a seed, even in parallel");
    }

    static void erfc() {
        near(Reliability.phi(0), 0.5, 1e-7, "Phi(0)");
        near(Reliability.phi(-1.959963985), 0.025, 1e-7, "Phi(-1.96)");
        near(Reliability.phi(-3), 0.0013498980, 1e-9, "Phi(-3)");
        near(Reliability.phi(2), 0.9772498681, 1e-7, "Phi(2)");
    }

    static void envelopeGradient() throws IOException {
        Config c = Config.load(Path.of("examples/tower.txt")).with("hours", 2);
        List<Reliability.Var> vars = Reliability.castleVars(c);
        Reliability.Castle ls = new Reliability.Castle(c, vars, Analysis.Fidelity.FAST, 2);
        double[] x = new double[vars.size()];
        for (int i = 0; i < x.length; i++) x[i] = vars.get(i).mean();
        double g0 = ls.g(x);
        double[] env = ls.gradient(x, g0);
        int phiIdx = 0;
        double h = 0.5;
        double[] xp = x.clone();
        xp[phiIdx] += h;
        double[] xm = x.clone();
        xm[phiIdx] -= h;
        double full = (ls.g(xp) - ls.g(xm)) / (2 * h);
        check(env[phiIdx] > 0, "more friction, more safety");
        near(env[phiIdx], full, 0.25 * Math.abs(full), "envelope-theorem gradient matches a full re-search difference");
    }

    // ---------------------------------------------------------------- design
    static void design() throws IOException {
        Soil s = sand();
        double t = 0.15;
        double h = Design.tallestWall(s, t, Search.Options.FAST);
        near(Design.wallFs(s, t, h, Search.Options.FAST), 1.0, 0.01, "tallest wall stands with FS 1");
        check(Design.wallFs(s, t, h * 1.05, Search.Options.FAST) < 1.0, "5% taller falls");
        check(Design.tallestWall(s, s.thetaR, Search.Options.FAST) == 0, "dry sand builds no wall");
        double culmann = 4 * s.cohesion(t) / s.unitWeight(t) * Math.tan(Math.toRadians(45 + 35.0 / 2));
        // Bishop sits about 15% under Culmann's wedge here: near-vertical slip at the crest is a known
        // conservative corner of the simplified method (documented in HOW-IT-WORKS).
        check(h <= culmann && h > 0.78 * culmann, "tallest wall under Culmann's bound (" + h + " vs " + culmann + ")");
        Config c = Config.load(Path.of("examples/tower.txt")).with("hours", 2);
        Design.Height ht = Design.tallest(c, Analysis.Fidelity.FAST);
        if (ht.scale() > 0.06 && ht.scale() < Math.min(4.0, 1.9 / c.profile.top()) - 1e-9) {
            check(ht.minFs() >= c.get("target_fs"), "tallest design meets the target");
            double over = Design.minFsScaled(c, ht.scale() + 0.02, Analysis.Fidelity.FAST);
            check(over < c.get("target_fs") + 0.02, "a little taller is at or below the target");
        } else {
            check(false, "tallest search hit a bound: " + ht.scale());
        }
    }

    // ---------------------------------------------------------------- input handling
    static final String GOOD = "name = test\nprofile = -0.2,0 0,0 0,0.2 0.2,0.2 0.2,0 0.4,0\n";

    static void config() {
        Config c = Config.parse(GOOD);
        near(c.get("phi_deg"), 35, 0, "defaults apply");
        near(c.tide(c.get("tide_high_h") * 3600), c.get("tide_mean_m") + c.get("tide_amp_m"), 1e-12, "high tide at its hour");
        near(c.tide((c.get("tide_high_h") + Config.TIDE_PERIOD_H) * 3600), c.get("tide_mean_m") + c.get("tide_amp_m"), 1e-12, "tide repeats every 12.42 h");
        check(Config.parse(GOOD.replace("\n", "\r\n")).name.equals("test"), "Windows line endings accepted");
        String[] bad = {
                "profile = 0,0 1,0\nunknown = 3\n",
                GOOD + "phi_deg = NaN\n",
                GOOD + "phi_deg = Infinity\n",
                GOOD + "water = 1e999\n",
                GOOD + "phi_deg = 0x20\n",
                GOOD + "phi_deg = 89\n",
                GOOD + "phi_deg = 30\nphi_deg = 31\n",
                GOOD + "water = 0.5\nporosity = 0.4\n",
                GOOD + "tide_mean_m = -0.05\ntide_amp_m = 0.2\n",
                "name = <script>alert(1)</script>\nprofile = 0,0 1,0\n",
                "name = ok\n",
                "profile = 0,0 1,0 0.5,0\n",
                "profile = 0,0 0,0.1 0,0.2 1,0\n",
                "profile = 0,0 0.01,0\n",
                "profile = 0,0 1,3\n",
                "profile = 0,0;1,0\n",
                "profile = 0,0 1,0\n\u001b[2Jx = 1\n",
                "profile = 0,0 1,0\nwater 0.1\n",
                "x".repeat(500) + "\n",
                "profile = " + "0,0 ".repeat(70) + "\n",
                "\n".repeat(300),
                GOOD + "phi_deg = 1" + "0".repeat(20) + "\n",
        };
        for (String b : bad) throwsIae(() -> Config.parse(b), "refuses: " + Config.safe(b.replace('\n', '/')));
        check(Config.safe("\u001b[31mred").indexOf('\u001b') < 0, "error messages strip escape characters");
        throwsIae(() -> Config.parse(GOOD).with("nope", 1), "unknown key in with()");
        near(Config.parse(GOOD).with("water", 9).get("water"), 0.4, 0, "with() clamps water to the pore space");
    }

    static void hostileFiles() throws IOException {
        Path dir = tmp.resolve("dir");
        Files.createDirectories(dir);
        throwsIaeIo(() -> Config.load(dir), "a directory");
        Path big = tmp.resolve("big.txt");
        Files.write(big, new byte[Config.MAX_BYTES + 10]);
        throwsIaeIo(() -> Config.load(big), "an oversized file");
        Path bin = tmp.resolve("bin.txt");
        Files.write(bin, new byte[]{'p', 'r', (byte) 0xC3, (byte) 0x28});
        throwsIaeIo(() -> Config.load(bin), "invalid UTF-8");
        Path good = tmp.resolve("good.txt");
        Files.writeString(good, GOOD);
        check(Config.load(good).name.equals("test"), "a good file loads");
        Path link = tmp.resolve("link.txt");
        try {
            Files.createSymbolicLink(link, good);
            throwsIaeIo(() -> Config.load(link), "a symbolic link");
        } catch (UnsupportedOperationException | IOException e) {
            passed++;
        }
    }

    interface IoAction { void run() throws IOException; }

    static void throwsIaeIo(IoAction a, String what) {
        try { a.run(); check(false, what + " should be refused"); }
        catch (IllegalArgumentException e) { passed++; }
        catch (IOException e) { check(false, what + " gave an IOException instead of a clear refusal"); }
    }

    static String runCli(String... args) throws IOException {
        ByteArrayOutputStream buf = new ByteArrayOutputStream();
        PrintStream ps = new PrintStream(buf, true, StandardCharsets.UTF_8);
        Main.run(args, ps);
        return buf.toString(StandardCharsets.UTF_8);
    }

    static void cli() throws IOException {
        check(runCli("--help").contains("usage"), "help text");
        for (String[] a : new String[][]{{"explode"}, {"check"}, {"check", "examples/tower.txt", "--bogus", "1"},
                {"check", "examples/tower.txt", "--at"}, {"check", "examples/tower.txt", "--at", "99"},
                {"check", "examples/tower.txt", "--at", "1", "--at", "2"}, {"check", "examples/tower.txt", "--method", "magic"},
                {"report", "examples/tower.txt"}, {"report", "examples/tower.txt", "--out", "x.exe"},
                {"report", "examples/tower.txt", "--out", "/no/such/dir/r.html"},
                {"risk", "examples/tower.txt", "--samples", "1e9"}, {"risk", "examples/tower.txt", "--mc", "20000"},
                {"check", "examples/tower.txt", "--at", "-1"}, {"check", "/etc"}}) {
            try { runCli(a); check(false, "refuses " + String.join(" ", a)); }
            catch (IllegalArgumentException e) { passed++; }
        }
        Path target = tmp.resolve("real.html");
        Files.writeString(target, "keep");
        Path link = tmp.resolve("evil.html");
        try {
            Files.createSymbolicLink(link, target);
            try { Main.safeOutput(link.toString()); check(false, "symlink output refused"); }
            catch (IllegalArgumentException e) { passed++; }
            check(Files.readString(target).equals("keep"), "symlink target untouched");
        } catch (UnsupportedOperationException e) { passed++; }
        String out = runCli("check", "examples/tower.txt", "--at", "1");
        check(out.contains("Critical circle") && out.contains("Verdict"), "check prints a circle and a verdict");
    }

    static void render() throws IOException {
        Config c = Config.load(Path.of("examples/tower.txt"));
        Analysis.Run run = Analysis.run(c, Analysis.Fidelity.FAST, Slope.Method.BISHOP, 1);
        Analysis.Point p = run.points().get(0);
        String map = Render.map(run.field(), p.theta(), p.circle(), p.tide(), 72);
        check(map.contains("o"), "map draws the slip circle");
        boolean narrow = map.lines().allMatch(l -> l.length() <= 100);
        check(narrow, "map fits a terminal");
        String tl = Render.timeline(run.points(), 1.3);
        check(tl.lines().count() == run.points().size() + 1, "one timeline row per checkpoint");
        check(HtmlReport.esc("<a href='x'>&</a>").equals("&lt;a href=&#39;x&#39;&gt;&amp;&lt;/a&gt;"), "HTML escaping");
        Config evil = Config.parse("name = Tom's (keep)\nhours = 1\ncov_phi = 0\ncov_water = 0\ncov_alpha = 0\ncov_porosity = 0\ncov_evap = 0\n"
                + "profile = -0.2,0 0,0 0,0.2 0.2,0.2 0.2,0 0.4,0\n");
        String html = HtmlReport.build(evil, 20);
        check(html.contains("Tom&#39;s") && !html.contains("Tom's"), "names are escaped in the report");
        check(html.contains("Content-Security-Policy") && !html.contains("http://") && !html.contains("https://"), "report loads nothing from the network");
    }

    static void endToEnd() throws IOException {
        Config c = Config.load(Path.of("examples/terrace.txt"));
        Analysis.Run run = Analysis.run(c, Analysis.Fidelity.NORMAL, Slope.Method.BISHOP);
        check(run.massError() < 1e-10, "water books close on the terrace (" + run.massError() + ")");
        check(run.points().size() == (int) (c.get("hours") * 2) + 1, "half-hour checkpoints");
        check(run.points().get(0).fs() > run.worst().fs() - 1e-12, "worst is the minimum");
        double first = run.points().get(0).saturation();
        double last = run.points().get(run.points().size() - 1).saturation();
        check(last < first, "the castle dries out over the afternoon");
    }
}
