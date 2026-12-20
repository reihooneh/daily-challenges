package throngcast;

import java.io.IOException;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Set;

/** Command line: crowd nowcasts, crush-risk forecasts, gate metering, egress and sensor planning. */
public final class Main {
    private Main() { }

    static final String USAGE = """
            throngcast - reads a venue's gate and door counts, works out how crowded every zone really is,
            forecasts where crowd density will pass the safe limit, and plans gate metering to stop it.

            usage: throngcast <command> <venue> [counts.csv] [options]

              check     <venue>               validate the venue; capacities, levels of service, hand egress calc
              simulate  <venue> --out FILE    make a synthetic event (hidden truth) and its sensor reports
              nowcast   <venue> <counts>      density in every zone now, with intervals; learned arrivals/dwell; QC
              forecast  <venue> <counts>      chance each zone passes the limit, when, and how high it peaks
              meter     <venue> <counts>      gate admission plan keeping P(any zone over limit) under a target
              egress    <venue> <counts>      how long clearing the site would take right now, as a distribution
              sensors   <venue> <counts>      the 1-3 extra counters or cameras that would cut forecast doubt most
              validate  <venue>               twin experiments: filter vs no-data baseline, calibration, Brier
              report    <venue> <counts> --out FILE   everything above as one HTML page (no scripts)
              bench                           timings on the example-sized venue

            options: --members N (default 300)  --seed N  --at SECONDS  --horizon SECONDS (default 1800)
                     --block SECONDS (300)  --target P (0.1)  --egress-target SECONDS (600)  --k N (3)
                     --runs N (20)  --until SECONDS (3600)  --fault SENSOR  --meter  --budget SECONDS (120)
            """;

    public static void main(String[] args) {
        int code;
        try {
            java.io.PrintStream ps = new java.io.PrintStream(new java.io.FileOutputStream(java.io.FileDescriptor.out), true, java.nio.charset.StandardCharsets.UTF_8);
            code = run(args, ps::print);
            ps.flush();
        } catch (IllegalArgumentException | IllegalStateException e) {
            System.err.println("throngcast: " + e.getMessage());
            code = 2;
        } catch (IOException e) {
            System.err.println("throngcast: cannot read or write a file (" + e.getClass().getSimpleName() + ")");
            code = 2;
        }
        System.exit(code);
    }

    interface Out { void print(String s); }

    static final Set<String> FLAGS = Set.of("meter");
    static final Set<String> KEYS = Set.of("members", "seed", "at", "horizon", "block", "target", "egress-target", "k",
            "runs", "until", "fault", "budget", "out", "meter");

    static int run(String[] args, Out out) throws IOException {
        if (args.length == 0 || args[0].equals("-h") || args[0].equals("--help")) { out.print(USAGE); return args.length == 0 ? 2 : 0; }
        if (args.length > 40) throw new IllegalArgumentException("too many arguments");
        String cmd = args[0];
        List<String> pos = new ArrayList<>();
        Map<String, String> opt = new HashMap<>();
        for (int i = 1; i < args.length; i++) {
            String a = args[i];
            if (a.startsWith("--")) {
                String k = a.substring(2);
                if (!KEYS.contains(k)) throw new IllegalArgumentException("unknown option --" + Venue.shorten(k));
                if (FLAGS.contains(k)) { opt.put(k, "1"); continue; }
                if (i + 1 >= args.length) throw new IllegalArgumentException("--" + k + " needs a value");
                opt.put(k, args[++i]);
            } else pos.add(a);
        }
        Deadline dl = new Deadline(dbl(opt, "budget", 120, 1, 3600));
        if (cmd.equals("bench")) { out.print(Bench.run()); return 0; }
        if (pos.isEmpty()) throw new IllegalArgumentException("missing venue file\n" + USAGE);
        Venue v = Venue.load(Path.of(pos.get(0)));
        Model m = new Model(v);
        int members = (int) dbl(opt, "members", 300, 20, 5000);
        long seed = (long) dbl(opt, "seed", 1, 0, 1e15);
        switch (cmd) {
            case "check" -> { out.print(Commands.check(v)); return 0; }
            case "simulate" -> {
                String o = opt.get("out");
                if (o == null) throw new IllegalArgumentException("simulate needs --out FILE");
                int fault = -1;
                if (opt.containsKey("fault")) {
                    for (int i = 0; i < v.sensors.size(); i++) if (v.sensors.get(i).id().equals(opt.get("fault"))) fault = i;
                    if (fault < 0) throw new IllegalArgumentException("unknown sensor for --fault");
                }
                double until = dbl(opt, "until", 3600, 60, 86400);
                Twin tw = Twin.simulate(m, seed, until, 60, fault);
                SafeFiles.writeText(Path.of(o), Counts.toCsv(tw.reports, v));
                out.print(Commands.simulated(v, m, tw));
                return 0;
            }
            case "validate" -> {
                Validation.Summary s = Validation.run(v, (int) dbl(opt, "runs", 20, 2, 500), (int) dbl(opt, "members", 150, 20, 2000),
                        dbl(opt, "until", 3600, 600, 86400), steps(m, dbl(opt, "horizon", 1800, 60, 14400)), opt.containsKey("meter"), seed, dl);
                out.print(Commands.validation(v, s));
                return 0;
            }
            default -> { }
        }
        if (pos.size() < 2) throw new IllegalArgumentException(cmd + " needs a counts file");
        if (pos.size() > 2) throw new IllegalArgumentException("too many file arguments");
        if (!Set.of("nowcast", "forecast", "meter", "egress", "sensors", "report").contains(cmd))
            throw new IllegalArgumentException("unknown command '" + Venue.shorten(cmd) + "'");
        List<Counts.Report> reports = Counts.load(Path.of(pos.get(1)), v);
        double last = reports.isEmpty() ? 0 : reports.get(reports.size() - 1).time();
        double at = dbl(opt, "at", last, 0, Counts.MAX_TIME);
        Enkf.Run run = new Enkf().run(m, reports, members, at, seed, true, dl);
        int horizon = steps(m, dbl(opt, "horizon", 1800, 60, 14400));
        switch (cmd) {
            case "nowcast" -> out.print(Commands.nowcast(v, m, run));
            case "forecast" -> out.print(Commands.forecast(v, m, Forecast.run(m, run.members, run.endTime, horizon, null, seed + 1, dl)));
            case "meter" -> {
                Meter.Plan p = Meter.plan(m, run.members, run.endTime, horizon, Math.max(1, steps(m, dbl(opt, "block", 300, 10, 3600))),
                        dbl(opt, "target", 0.1, 0.001, 0.49), seed + 2, dl);
                out.print(Commands.meter(v, m, p, run.endTime));
            }
            case "egress" -> out.print(Commands.egress(v, Egress.run(m, run.members, dbl(opt, "egress-target", 600, 30, 7200), dl)));
            case "sensors" -> {
                Forecast fc = Forecast.run(m, run.members, run.endTime, horizon, null, seed + 1, dl);
                int zone = fc.riskiestZone();
                out.print(Commands.sensors(v, Sensors.best(m, run.members, run.endTime, steps(m, 300), horizon, zone, (int) dbl(opt, "k", 3, 1, 3), seed + 3, dl), zone));
            }
            case "report" -> {
                String o = opt.get("out");
                if (o == null) throw new IllegalArgumentException("report needs --out FILE");
                Forecast fc = Forecast.run(m, run.members, run.endTime, horizon, null, seed + 1, dl);
                Meter.Plan p = m.ng > 0 ? Meter.plan(m, run.members, run.endTime, horizon, Math.max(1, steps(m, dbl(opt, "block", 300, 10, 3600))),
                        dbl(opt, "target", 0.1, 0.001, 0.49), seed + 2, dl) : null;
                Forecast fm = p == null ? null : Forecast.run(m, run.members, run.endTime, horizon, p.rate, seed + 1, dl);
                Egress.Result eg = Egress.run(m, run.members, dbl(opt, "egress-target", 600, 30, 7200), dl);
                SafeFiles.writeText(Path.of(o), HtmlReport.render(v, m, run, fc, p, fm, eg));
                out.print(Render.f("wrote %s%n", Path.of(o).getFileName()));
            }
            default -> throw new IllegalArgumentException("unknown command");
        }
        return 0;
    }

    static int steps(Model m, double seconds) { return Math.max(1, (int) Math.round(seconds / m.dt)); }

    static double dbl(Map<String, String> opt, String k, double def, double lo, double hi) {
        String s = opt.get(k);
        if (s == null) return def;
        return Venue.num(s, "--" + k, lo, hi);
    }

    static String pct(double p) { return String.format(Locale.ROOT, "%.0f%%", 100 * p); }
}
