package throngcast;

import java.io.IOException;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.List;
import java.util.Locale;

/**
 * Sensor reports from a CSV file with rows {@code time,sensor,value}: time in seconds since the start,
 * a counter's people crossing since its previous report, or a camera's occupancy estimate.
 * Rows at the same time form one report that is assimilated in a single analysis.
 */
final class Counts {
    static final long MAX_BYTES = 8L << 20;
    static final int MAX_ROWS = 200_000;
    static final double MAX_TIME = 2 * 86400;

    /** One batch of readings taken at the same time. */
    record Report(double time, int[] sensor, double[] value) { }

    private Counts() { }

    static List<Report> load(Path p, Venue v) throws IOException {
        return parse(SafeFiles.readText(p, MAX_BYTES), v);
    }

    static List<Report> parse(String text, Venue v) {
        String[] lines = text.split("\r?\n", -1);
        if (lines.length > MAX_ROWS + 2) throw new IllegalArgumentException("counts file has more than " + MAX_ROWS + " rows");
        List<Report> out = new ArrayList<>();
        double curT = Double.NaN;
        List<Integer> sid = new ArrayList<>();
        List<Double> val = new ArrayList<>();
        boolean[] seen = new boolean[v.sensors.size()];
        for (int n = 0; n < lines.length; n++) {
            String line = lines[n].strip();
            if (line.isEmpty() || line.startsWith("#")) continue;
            if (line.length() > 200) throw new IllegalArgumentException("counts line " + (n + 1) + ": too long");
            String[] f = line.split(",", -1);
            if (f.length != 3) throw new IllegalArgumentException("counts line " + (n + 1) + ": expected time,sensor,value");
            if (n == 0 && f[0].strip().equalsIgnoreCase("time")) continue;
            try {
                double t = Venue.num(f[0].strip(), "time", 0, MAX_TIME);
                String name = f[1].strip();
                int s = -1;
                for (int i = 0; i < v.sensors.size(); i++) if (v.sensors.get(i).id().equals(name)) s = i;
                if (s < 0) throw new IllegalArgumentException("unknown sensor '" + Venue.shorten(name) + "'");
                double x = Venue.num(f[2].strip(), "value", 0, 1e7);
                if (!Double.isNaN(curT) && t < curT) throw new IllegalArgumentException("times must not go backwards");
                if (Double.isNaN(curT) || t != curT) {
                    if (!sid.isEmpty()) out.add(pack(curT, sid, val));
                    sid.clear(); val.clear();
                    java.util.Arrays.fill(seen, false);
                    curT = t;
                }
                if (seen[s]) throw new IllegalArgumentException("sensor " + name + " reported twice at the same time");
                seen[s] = true;
                sid.add(s); val.add(x);
            } catch (IllegalArgumentException e) {
                throw new IllegalArgumentException(String.format(Locale.ROOT, "counts line %d: %s", n + 1, e.getMessage()));
            }
        }
        if (!sid.isEmpty()) out.add(pack(curT, sid, val));
        return out;
    }

    private static Report pack(double t, List<Integer> s, List<Double> x) {
        int[] a = new int[s.size()];
        double[] b = new double[x.size()];
        for (int i = 0; i < a.length; i++) { a[i] = s.get(i); b[i] = x.get(i); }
        return new Report(t, a, b);
    }

    static String toCsv(List<Report> reports, Venue v) {
        StringBuilder b = new StringBuilder("time,sensor,value\n");
        for (Report r : reports)
            for (int i = 0; i < r.sensor().length; i++)
                b.append(String.format(Locale.ROOT, "%.0f,%s,%.0f%n", r.time(), v.sensors.get(r.sensor()[i]).id(), r.value()[i]));
        return b.toString();
    }
}
