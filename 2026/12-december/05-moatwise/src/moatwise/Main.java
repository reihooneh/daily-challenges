package moatwise;

import java.io.IOException;
import java.io.OutputStream;
import java.io.PrintStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.LinkOption;
import java.nio.file.Path;
import java.nio.file.StandardOpenOption;
import java.util.HashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Set;

/** Command line: moatwise &lt;command&gt; castle.txt [options]. */
public final class Main {
    static final String USAGE = """
            Moatwise: will your sandcastle stand, and for how long?

            usage: moatwise <command> <castle.txt> [options]

              check   <castle>  [--at HOURS] [--method bishop|fellenius]
                      the critical slip circle now (or after HOURS), drawn on a wetness map
              dry     <castle>  the factor of safety hour by hour as the sun dries it and the tide turns
              mix     <castle>  suction, cohesion and the tallest vertical wall for each water content
              risk    <castle>  [--samples N<=1000] [--mc N<=2000] [--seed S]
                      chance of collapse (FORM design point, checked by importance sampling)
              design  <castle>  the water to mix in, and how tall this shape can be built
              report  <castle>  --out FILE.html   everything above as one self-contained page
              bench             timings and accuracy against brute force
            """;

    static final long TIME_LIMIT_NANOS = 10L * 60 * 1_000_000_000L;

    private Main() {}

    public static void main(String[] args) {
        PrintStream out = new PrintStream(new java.io.FileOutputStream(java.io.FileDescriptor.out), true, StandardCharsets.UTF_8);
        int code;
        Moisture.deadlineNanos = System.nanoTime() + TIME_LIMIT_NANOS;
        try {
            code = run(args, out);
        } catch (IllegalArgumentException e) {
            System.err.println("moatwise: " + e.getMessage());
            code = 2;
        } catch (IllegalStateException e) {
            System.err.println("moatwise: stopped after 10 minutes; use a coarser cell_m or fewer hours or samples");
            code = 3;
        } catch (IOException e) {
            System.err.println("moatwise: cannot read or write a file (" + e.getClass().getSimpleName() + ")");
            code = 1;
        }
        out.flush();
        System.exit(code);
    }

    static final Map<String, Set<String>> FLAGS = Map.of(
            "check", Set.of("--at", "--method"),
            "dry", Set.of(),
            "mix", Set.of(),
            "risk", Set.of("--samples", "--mc", "--seed"),
            "design", Set.of(),
            "report", Set.of("--out", "--samples"),
            "bench", Set.of());

    static int run(String[] args, PrintStream out) throws IOException {
        if (args.length == 0 || args[0].equals("-h") || args[0].equals("--help")) {
            out.print(USAGE);
            return args.length == 0 ? 2 : 0;
        }
        if (args.length > 12) throw new IllegalArgumentException("too many arguments");
        String cmd = args[0];
        Set<String> allowed = FLAGS.get(cmd);
        if (allowed == null) throw new IllegalArgumentException("unknown command '" + Config.safe(cmd) + "' (try --help)");
        if (cmd.equals("bench")) {
            Bench.run(out);
            return 0;
        }
        if (args.length < 2) throw new IllegalArgumentException(cmd + " needs a castle file");
        Map<String, String> opts = new HashMap<>();
        for (int i = 2; i < args.length; i++) {
            String f = args[i];
            if (!allowed.contains(f)) throw new IllegalArgumentException("unknown option '" + Config.safe(f) + "' for " + cmd);
            if (i + 1 >= args.length) throw new IllegalArgumentException(f + " needs a value");
            if (opts.put(f, args[++i]) != null) throw new IllegalArgumentException(f + " given twice");
        }
        Config c = Config.load(Path.of(args[1]));
        switch (cmd) {
            case "check" -> check(c, opts, out);
            case "dry" -> dry(c, out);
            case "mix" -> mix(c, out);
            case "risk" -> risk(c, opts, out);
            case "design" -> design(c, out);
            case "report" -> report(c, opts, out);
            default -> throw new IllegalStateException();
        }
        return 0;
    }

    static double num(Map<String, String> o, String k, double dflt, double lo, double hi) {
        String v = o.get(k);
        if (v == null) return dflt;
        double d = Config.number(v, 0);
        if (d < lo || d > hi) throw new IllegalArgumentException(k + " must be between " + lo + " and " + hi);
        return d;
    }

    static void header(Config c, PrintStream out) {
        Soil s = c.soil();
        double w = c.get("water");
        out.printf(Locale.ROOT, "%s: %.0f cm tall, sand at %.0f%% water (cohesion %.0f Pa, best mix %.0f%%)%n",
                c.name, c.profile.top() * 100, w * 100, s.cohesion(w), s.bestWater() * 100);
    }

    static void check(Config c, Map<String, String> o, PrintStream out) {
        double at = num(o, "--at", 0, 0, 48);
        String m = o.getOrDefault("--method", "bishop");
        Slope.Method method = switch (m) {
            case "bishop" -> Slope.Method.BISHOP;
            case "fellenius" -> Slope.Method.FELLENIUS;
            default -> throw new IllegalArgumentException("--method must be bishop or fellenius");
        };
        Analysis.Fidelity fid = Analysis.Fidelity.NORMAL;
        double snapped = Math.round(at / fid.checkEveryHours()) * fid.checkEveryHours();
        Analysis.Run run = Analysis.run(c, fid, method, snapped);
        Analysis.Point p = run.points().get(run.points().size() - 1);
        header(c, out);
        out.printf(Locale.ROOT, "After %.1f h, tide at %+.0f cm:%n%n", p.hours(), p.tide() * 100);
        out.print(Render.map(run.field(), p.theta(), p.circle(), p.tide(), 72));
        if (p.circle() == null) {
            out.println("\nNo slip circle thicker than min_slip_m exists: nothing here can slide.");
            return;
        }
        Ground g = Analysis.ground(c, run.field(), p.tide());
        double bishop = Slope.factor(g, p.circle(), Slope.Method.BISHOP, 0);
        double fell = Slope.factor(g, p.circle(), Slope.Method.FELLENIUS, 0);
        out.printf(Locale.ROOT, "%nCritical circle: centre (%.1f, %.1f) cm, radius %.1f cm, from x = %.1f to %.1f cm, %.1f cm thick%n",
                p.circle().xc() * 100, p.circle().yc() * 100, p.circle().r() * 100, p.circle().xa() * 100,
                p.circle().xb() * 100, Slope.thickness(g, p.circle()) * 100);
        out.printf(Locale.ROOT, "Factor of safety: %s (%s)   on that circle: Bishop %s, Fellenius %s%n",
                Render.fsText(p.fs()), m, Render.fsText(bishop), Render.fsText(fell));
        out.println(verdict(p.fs(), c.get("target_fs")));
    }

    static String verdict(double fs, double target) {
        if (fs < 1) return "Verdict: it falls. The sliding block above the 'o' line is heavier than the sand can hold.";
        if (fs < target) return String.format(Locale.ROOT, "Verdict: standing, but below your target of %.2f: a bump or a gust could take it.", target);
        return "Verdict: it stands, with margin.";
    }

    static void dry(Config c, PrintStream out) {
        Analysis.Run run = Analysis.run(c, Analysis.Fidelity.NORMAL, Slope.Method.BISHOP);
        header(c, out);
        out.println();
        out.print(Render.timeline(run.points(), c.get("target_fs")));
        Analysis.Point w = run.worst();
        out.printf(Locale.ROOT, "%nWeakest moment: %.1f h, factor of safety %s.%n", w.hours(), Render.fsText(w.fs()));
        out.print(Render.map(run.field(), w.theta(), w.circle(), w.tide(), 72));
        if (!Double.isNaN(run.collapseHours())) out.printf(Locale.ROOT, "Collapse expected at about %.1f h.%n", run.collapseHours());
        else if (!Double.isNaN(run.belowTargetHours())) out.printf(Locale.ROOT, "Below your target from about %.1f h, but it should not fall within %.0f h.%n", run.belowTargetHours(), c.get("hours"));
        else out.printf(Locale.ROOT, "Above your target the whole %.0f h.%n", c.get("hours"));
        Moisture f = run.field();
        double cellM3 = f.h * f.h * 1000; // litres per metre of castle per unit theta
        out.printf(Locale.ROOT, "Water books: %.2f L/m evaporated, %.2f L/m from the water table, closure error %.1e.%n",
                f.evaporated * cellM3, f.exchanged * cellM3, run.massError());
    }

    static void mix(Config c, PrintStream out) {
        Soil s = c.soil();
        header(c, out);
        out.println("\n  water  suction  suction stress  cohesion   tallest vertical wall (no drying)");
        List<Design.MixRow> rows = Design.mixTable(s, 13, Search.Options.FAST);
        double max = rows.stream().mapToDouble(Design.MixRow::tallestWall).max().orElse(1);
        for (Design.MixRow r : rows) {
            out.printf(Locale.ROOT, "  %4.1f%%  %5.1f cm  %8.0f Pa    %5.0f Pa   %5.1f cm %s%n", r.water() * 100,
                    r.suctionHead() * 100, r.suctionStress(), r.cohesion(), r.tallestWall() * 100,
                    Render.bar(r.tallestWall(), max, 30).stripTrailing());
        }
        double best = s.bestWater();
        out.printf(Locale.ROOT, "%nMost suction stress at %.1f%% water: a vertical wall up to %.1f cm. Dry sand (%.0f%%) and"
                        + " saturated sand (%.0f%%) hold nothing.%n", best * 100,
                Design.tallestWall(s, best, Search.Options.NORMAL) * 100, s.thetaR * 100, s.porosity * 100);
    }

    static void risk(Config c, Map<String, String> o, PrintStream out) {
        int samples = (int) num(o, "--samples", 80, 20, 1000);
        int mc = (int) num(o, "--mc", 0, 0, 2000);
        long seed = (long) num(o, "--seed", 7, 0, 1e9);
        List<Reliability.Var> vars = Reliability.castleVars(c);
        header(c, out);
        if (vars.isEmpty()) { out.println("Every spread (cov_*) is zero: nothing is uncertain."); return; }
        Reliability.Castle ls = new Reliability.Castle(c, vars, Analysis.Fidelity.FAST, c.get("hours"));
        long t0 = System.nanoTime();
        Reliability.Form f = Reliability.form(vars, ls);
        Reliability.Sampled is = Reliability.importance(vars, ls, f.u(), samples, seed);
        out.printf(Locale.ROOT, "%nFORM: reliability index beta = %.2f, chance of collapse within %.0f h = %s%s%n",
                f.beta(), c.get("hours"), pct(f.pf()), f.converged() ? "" : " (did not fully converge)");
        out.printf(Locale.ROOT, "Importance sampling at the design point (%d runs): %s +/- %s%n", is.samples(), pct(is.pf()), pct(is.stdError()));
        if (mc > 0) {
            Reliability.Sampled m = Reliability.monteCarlo(vars, ls, mc, seed + 1);
            out.printf(Locale.ROOT, "Plain Monte Carlo (%d runs): %s +/- %s%n", m.samples(), pct(m.pf()), pct(m.stdError()));
        }
        out.println("\n  input                         mean     most likely failure   share of the risk");
        for (int i = 0; i < vars.size(); i++) {
            Reliability.Var v = vars.get(i);
            double a2 = f.alpha()[i] * f.alpha()[i];
            out.printf(Locale.ROOT, "  %-28s %7.3f   %7.3f              %3.0f%% %s%n", v.label(), v.mean(), f.x()[i], a2 * 100,
                    Render.bar(a2, 1, 20).stripTrailing());
        }
        out.printf(Locale.ROOT, "%n(%.1f s; inputs whose design value sits below the mean weaken the castle as they fall.)%n",
                (System.nanoTime() - t0) / 1e9);
    }

    static String pct(double p) {
        if (p >= 0.001) return String.format(Locale.ROOT, "%.1f%%", p * 100);
        if (p <= 0) return "0%";
        return String.format(Locale.ROOT, "%.2g%%", p * 100);
    }

    static void design(Config c, PrintStream out) {
        header(c, out);
        Analysis.Fidelity fid = Analysis.Fidelity.FAST;
        Design.Mix mix = Design.bestMix(c, fid);
        out.printf(Locale.ROOT, "%nWater to mix in: %.1f%% by volume (you planned %.1f%%). Its weakest factor of safety over %.0f h is %.2f%s.%n",
                mix.water() * 100, c.get("water") * 100, c.get("hours"), mix.minFs(),
                Double.isNaN(mix.belowTargetHours()) ? ", above target throughout"
                        : String.format(Locale.ROOT, " (below target from %.1f h)", mix.belowTargetHours()));
        Design.Height now = Design.tallest(c, fid);
        Design.Height best = Design.tallest(c.with("water", mix.water()), fid);
        out.printf(Locale.ROOT, "Tallest version of this shape that keeps a factor of safety of %.2f for %.0f h:%n", c.get("target_fs"), c.get("hours"));
        out.printf(Locale.ROOT, "  with your mix:  %5.1f cm  (heights x %.2f)%n", now.height() * 100, now.scale());
        out.printf(Locale.ROOT, "  with best mix:  %5.1f cm  (heights x %.2f)%n", best.height() * 100, best.scale());
        out.printf(Locale.ROOT, "(%d moisture-and-stability runs at the fast setting)%n", mix.runs() + now.runs() + best.runs());
    }

    static void report(Config c, Map<String, String> o, PrintStream out) throws IOException {
        String dest = o.get("--out");
        if (dest == null) throw new IllegalArgumentException("report needs --out FILE.html");
        Path path = safeOutput(dest);
        int samples = (int) num(o, "--samples", 80, 20, 1000);
        String html = HtmlReport.build(c, samples);
        try (OutputStream os = Files.newOutputStream(path, LinkOption.NOFOLLOW_LINKS, StandardOpenOption.CREATE,
                StandardOpenOption.TRUNCATE_EXISTING, StandardOpenOption.WRITE)) {
            os.write(html.getBytes(StandardCharsets.UTF_8));
        }
        out.printf(Locale.ROOT, "Wrote %s (%d KB)%n", path.getFileName(), html.length() / 1024 + 1);
    }

    /** An output path must end in .html, sit in an existing directory and not be a symlink or a non-regular file. */
    static Path safeOutput(String dest) {
        if (dest.length() > 255 || !dest.endsWith(".html")) throw new IllegalArgumentException("--out must be a .html file name");
        Path p = Path.of(dest).toAbsolutePath().normalize();
        Path parent = p.getParent();
        if (parent == null || !Files.isDirectory(parent)) throw new IllegalArgumentException("--out directory does not exist");
        if (Files.isSymbolicLink(p)) throw new IllegalArgumentException("--out is a symbolic link");
        if (Files.exists(p, LinkOption.NOFOLLOW_LINKS) && !Files.isRegularFile(p, LinkOption.NOFOLLOW_LINKS)) {
            throw new IllegalArgumentException("--out exists and is not a regular file");
        }
        return p;
    }
}
