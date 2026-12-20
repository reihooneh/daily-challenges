package throngcast;

import java.util.List;
import java.util.Locale;

/** Plain-text output: aligned tables and a time-by-zone risk strip ("a map in text"). */
final class Render {
    private Render() { }

    static String f(String fmt, Object... a) { return String.format(Locale.ROOT, fmt, a); }

    static String clock(double s) {
        if (Double.isNaN(s)) return "-";
        if (Double.isInfinite(s)) return "never";
        long t = Math.round(s);
        return f("%d:%02d:%02d", t / 3600, (t / 60) % 60, t % 60);
    }

    static String mmss(double s) {
        if (Double.isInfinite(s)) return "trapped";
        long t = Math.round(s);
        return f("%d:%02d", t / 60, t % 60);
    }

    /** A table with right-aligned numeric-looking cells and left-aligned text. */
    static String table(String[] head, List<String[]> rows) {
        int[] w = new int[head.length];
        for (int i = 0; i < head.length; i++) w[i] = head[i].length();
        for (String[] r : rows) for (int i = 0; i < r.length; i++) w[i] = Math.max(w[i], r[i].length());
        StringBuilder b = new StringBuilder();
        line(b, head, w);
        StringBuilder sep = new StringBuilder();
        for (int i = 0; i < w.length; i++) sep.append(i == 0 ? "" : "  ").append("-".repeat(w[i]));
        b.append(sep).append('\n');
        for (String[] r : rows) line(b, r, w);
        return b.toString();
    }

    private static void line(StringBuilder b, String[] r, int[] w) {
        StringBuilder l = new StringBuilder();
        for (int i = 0; i < r.length; i++) {
            if (i > 0) l.append("  ");
            boolean num = !r[i].isEmpty() && (Character.isDigit(r[i].charAt(0)) || r[i].charAt(0) == '-' || r[i].charAt(0) == '<' || r[i].charAt(0) == '>');
            String pad = " ".repeat(w[i] - r[i].length());
            l.append(num && i > 0 ? pad + r[i] : r[i] + pad);
        }
        b.append(l.toString().stripTrailing()).append('\n');
    }

    static char riskChar(double p) {
        if (p <= 0) return ' ';
        if (p < 0.05) return '.';
        if (p < 0.2) return ':';
        if (p < 0.5) return '=';
        if (p < 0.8) return '#';
        return '@';
    }

    /** Zones down, time across: each cell is the probability that zone is above the limit then. */
    static String strip(Venue v, Forecast f, int cols) {
        int steps = f.times.length;
        int c = Math.min(cols, steps);
        int labelW = 4;
        for (Venue.Zone z : v.zones) labelW = Math.max(labelW, Math.min(14, z.id().length()));
        StringBuilder b = new StringBuilder();
        b.append(" ".repeat(labelW + 2)).append(clock(f.times[0]));
        String endS = clock(f.times[steps - 1]);
        int gap = c - clock(f.times[0]).length() - endS.length();
        b.append(" ".repeat(Math.max(1, gap))).append(endS).append('\n');
        for (int z = 0; z < v.nz(); z++) {
            String id = v.zones.get(z).id();
            if (id.length() > labelW) id = id.substring(0, labelW);
            b.append(id).append(" ".repeat(labelW - id.length())).append(" |");
            for (int i = 0; i < c; i++) {
                int a = (int) ((long) i * steps / c), e = (int) Math.max(a + 1, (long) (i + 1) * steps / c);
                double p = 0;
                for (int s = a; s < e; s++) p = Math.max(p, f.pOver[s][z]);
                b.append(riskChar(p));
            }
            b.append("|\n");
        }
        b.append(" ".repeat(labelW + 2)).append("key: ' ' 0  . <5%  : <20%  = <50%  # <80%  @ 80%+  (chance above ")
                .append(f("%.1f", v.limit)).append(" p/m²)\n");
        return b.toString();
    }

    static String bar(double frac, int width) {
        int n = (int) Math.round(Math.max(0, Math.min(1, frac)) * width);
        return "#".repeat(n) + ".".repeat(width - n);
    }
}
