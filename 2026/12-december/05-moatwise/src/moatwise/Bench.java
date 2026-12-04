package moatwise;

import java.io.PrintStream;
import java.util.List;
import java.util.Locale;

/** A small benchmark: speed of each engine, and the search's accuracy against brute force. */
final class Bench {
    private Bench() {}

    static final String TOWER = """
            name = bench tower
            water = 0.14
            profile = -0.30,0 0,0 0,0.30 0.25,0.30 0.25,0 0.55,0
            """;

    static void run(PrintStream out) {
        Config c = Config.parse(TOWER);
        out.println("Moatwise benchmark (single run each after one warm-up; times vary by machine)\n");
        for (int rep = 0; rep < 2; rep++) {
            boolean show = rep == 1;
            long t0 = System.nanoTime();
            Moisture f = Analysis.field(c, 1.0);
            int steps = 360;
            for (int i = 0; i < steps; i++) f.step(60);
            double ms = (System.nanoTime() - t0) / 1e6;
            if (show) out.printf(Locale.ROOT, "  moisture: %d cells x %d steps of 60 s       %8.1f ms  (%.1f Picard iterations per step, %.0f CG per solve)%n",
                    f.nx * f.ny, steps, ms, (double) f.picardIterations / steps, (double) f.cgIterations / f.picardIterations);

            Ground g = Analysis.ground(c, f, c.tide(f.time));
            Slope.Circle circle = Slope.fromChord(g, -0.1, 0.25, 0.6);
            int n = 20000;
            double sink = 0;
            t0 = System.nanoTime();
            for (int i = 0; i < n; i++) sink += Slope.factor(g, circle, Slope.Method.BISHOP, 0);
            ms = (System.nanoTime() - t0) / 1e6;
            if (show) out.printf(Locale.ROOT, "  Bishop factor of safety, %d slices          %8.2f us each%s%n", Slope.SLICES, ms * 1000 / n, sink > 0 ? "" : " ");

            t0 = System.nanoTime();
            Search.Result fast = Search.critical(g, Slope.Method.BISHOP, 0.02, Search.Options.FAST, null);
            double tFast = (System.nanoTime() - t0) / 1e6;
            t0 = System.nanoTime();
            Search.Result normal = Search.critical(g, Slope.Method.BISHOP, 0.02, Search.Options.NORMAL, null);
            double tNormal = (System.nanoTime() - t0) / 1e6;
            t0 = System.nanoTime();
            Search.Result brute = Search.critical(g, Slope.Method.BISHOP, 0.02, Search.Options.BRUTE, null);
            double tBrute = (System.nanoTime() - t0) / 1e6;
            if (show) {
                out.printf(Locale.ROOT, "  circle search, fast   (%6d circles)        %8.1f ms  FS %.4f  (%+.2f%% vs brute)%n", fast.evaluations(), tFast, fast.fs(), 100 * (fast.fs() / brute.fs() - 1));
                out.printf(Locale.ROOT, "  circle search, normal (%6d circles)        %8.1f ms  FS %.4f  (%+.2f%% vs brute)%n", normal.evaluations(), tNormal, normal.fs(), 100 * (normal.fs() / brute.fs() - 1));
                out.printf(Locale.ROOT, "  brute-force grid      (%6d circles)        %8.1f ms  FS %.4f%n", brute.evaluations(), tBrute, brute.fs());
            }

            t0 = System.nanoTime();
            Analysis.Run run = Analysis.run(c, Analysis.Fidelity.NORMAL, Slope.Method.BISHOP);
            ms = (System.nanoTime() - t0) / 1e6;
            if (show) out.printf(Locale.ROOT, "  full 6 h run, normal (%d checkpoints)        %8.1f ms  water books closed to %.1e%n", run.points().size(), ms, run.massError());
            t0 = System.nanoTime();
            Analysis.run(c, Analysis.Fidelity.FAST, Slope.Method.BISHOP);
            ms = (System.nanoTime() - t0) / 1e6;
            if (show) out.printf(Locale.ROOT, "  full 6 h run, fast                          %8.1f ms%n", ms);

            if (show) {
                List<Reliability.Var> vars = Reliability.castleVars(c);
                Reliability.Castle ls = new Reliability.Castle(c, vars, Analysis.Fidelity.FAST, 6);
                t0 = System.nanoTime();
                Reliability.Form form = Reliability.form(vars, ls);
                ms = (System.nanoTime() - t0) / 1e6;
                out.printf(Locale.ROOT, "  FORM design point (%d inputs, %d iterations)   %8.1f ms  beta %.2f%n", vars.size(), form.iterations(), ms, form.beta());
            }
        }
    }
}
