package moatwise;

import java.util.List;
import java.util.Locale;

/** Text output: a cross-section map shaded by wetness with the slip circle drawn in, and timelines. */
public final class Render {
    static final String SHADES = ".:-=+*#%@";

    private Render() {}

    /**
     * A cross-section map, at most cols characters wide. Sand is shaded from '.' (dry) to '@'
     * (saturated); the slip surface is 'o', and the water table is '~'.
     */
    public static String map(Moisture f, double[] theta, Slope.Circle c, double level, int cols) {
        double span = f.hyd.saturated() - f.hyd.residual();
        int w = Math.min(cols, f.nx);
        double sx = (double) f.nx / w;
        double cellW = f.h * sx;
        double cellH = cellW * 2; // terminal characters are about twice as tall as wide
        int rows = Math.max(4, (int) Math.ceil((f.ny * f.h) / cellH));
        StringBuilder sb = new StringBuilder();
        for (int r = rows - 1; r >= 0; r--) {
            double ylo = f.y0 + r * cellH;
            double yhi = ylo + cellH;
            double ymid = (ylo + yhi) / 2;
            StringBuilder line = new StringBuilder();
            for (int col = 0; col < w; col++) {
                double xmid = f.x0 + (col + 0.5) * cellW;
                double surf = f.profile.surface(xmid);
                char ch;
                if (ymid >= surf) {
                    ch = ymid < level ? '~' : ' ';
                } else {
                    double sum = 0;
                    int cnt = 0;
                    int i0 = (int) Math.floor(col * sx);
                    int i1 = Math.max(i0 + 1, (int) Math.floor((col + 1) * sx));
                    int j0 = Math.max(0, (int) Math.floor((ylo - f.y0) / f.h));
                    int j1 = Math.min(f.ny, Math.max(j0 + 1, (int) Math.ceil((yhi - f.y0) / f.h)));
                    for (int j = j0; j < j1; j++) {
                        for (int i = i0; i < Math.min(f.nx, i1); i++) {
                            int k = f.id(i, j);
                            if (f.soil[k]) { sum += (theta[k] - f.hyd.residual()) / span; cnt++; }
                        }
                    }
                    double se = cnt == 0 ? 0 : sum / cnt;
                    int idx = (int) Math.min(SHADES.length() - 1, Math.max(0, Math.floor(se * SHADES.length())));
                    ch = SHADES.charAt(idx);
                    if (level >= ylo && level < yhi) ch = '~';
                }
                if (c != null && onArc(c, f.x0 + col * cellW, f.x0 + (col + 1) * cellW, ylo, yhi, f.profile)) ch = 'o';
                line.append(ch);
            }
            String s = line.toString().replaceAll("\\s+$", "");
            String label = Math.abs(ymid) < cellH / 2 ? " beach" : "";
            sb.append(String.format(Locale.ROOT, "%6.0f cm |", ymid * 100)).append(s).append(label).append('\n');
        }
        sb.append("          +").append("-".repeat(w)).append('\n');
        sb.append(String.format(Locale.ROOT, "           x from %.0f to %.0f cm   shading: dry %s wet   o slip surface   ~ water table%n",
                f.x0 * 100, (f.x0 + f.nx * f.h) * 100, SHADES));
        return sb.toString();
    }

    /** Does the circle's lower arc between its entry and exit pass through this character cell, under the surface? */
    static boolean onArc(Slope.Circle c, double xl, double xr, double ylo, double yhi, Profile p) {
        double a = Math.max(xl, c.xa());
        double b = Math.min(xr, c.xb());
        if (a > b) return false;
        double ya = c.arc(a);
        double yb = c.arc(b);
        double lo = Math.min(ya, yb);
        double hi = Math.max(ya, yb);
        if (c.xc() > a && c.xc() < b) lo = c.yc() - c.r();
        if (hi < ylo || lo >= yhi) return false;
        double ymid = Math.max(ylo, Math.min(yhi, (Math.max(lo, ylo) + Math.min(hi, yhi)) / 2));
        return ymid <= p.surface((a + b) / 2) + 1e-9;
    }

    public static String bar(double v, double max, int width) {
        int n = (int) Math.round(Math.max(0, Math.min(1, v / max)) * width);
        return "#".repeat(n) + " ".repeat(width - n);
    }

    public static String timeline(List<Analysis.Point> pts, double target) {
        StringBuilder sb = new StringBuilder();
        sb.append("  hour   tide    wet   factor of safety (| = 1.0, ! = target)\n");
        double max = 0;
        for (Analysis.Point p : pts) if (Double.isFinite(p.fs())) max = Math.max(max, p.fs());
        max = Math.max(max, target * 1.2);
        int width = 40;
        for (Analysis.Point p : pts) {
            char[] b = bar(Double.isFinite(p.fs()) ? p.fs() : max, max, width).toCharArray();
            int one = (int) Math.round(1.0 / max * width);
            int tg = (int) Math.round(target / max * width);
            if (one < width) b[one] = b[one] == '#' ? '|' : ':';
            if (tg < width) b[tg] = b[tg] == '#' ? '!' : '.';
            String status = p.fs() < 1 ? "falls" : p.fs() < target ? "at risk" : "holds";
            sb.append(String.format(Locale.ROOT, "  %4.1f  %+5.0fcm  %3.0f%%  %s %s  %s%n", p.hours(), p.tide() * 100,
                    p.saturation() * 100, new String(b), fsText(p.fs()), status));
        }
        return sb.toString();
    }

    public static String fsText(double fs) {
        return Double.isFinite(fs) ? String.format(Locale.ROOT, "%5.2f", fs) : "  inf";
    }
}
