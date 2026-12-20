package throngcast;

import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.Base64;
import java.util.Locale;

/**
 * One self-contained HTML page in a Pixel Art style: a 16-colour palette, square pixels, stepped borders and
 * a monospace system font. No scripts, no external files, no inline style attributes: the only CSS is one
 * block whose SHA-256 hash is pinned in the Content-Security-Policy, and every visual is inline SVG built from
 * squares. All text from the venue file is HTML-escaped.
 */
final class HtmlReport {
    private HtmlReport() { }

    // PICO-8-like 16-colour palette, chosen by hand; every colour used is listed here.
    static final String INK = "#1d2b53", DARK = "#0b1020", PAPER = "#fff1e8", GREY = "#5f574f", LIGHT = "#c2c3c7";
    static final String GREEN = "#00e436", YELLOW = "#ffec27", ORANGE = "#ffa300", RED = "#ff004d", BLUE = "#29adff", PINK = "#ff77a8";

    static final String CSS = """
            :root{--bg:#0b1020;--panel:#1d2b53;--ink:#fff1e8;--dim:#c2c3c7;--line:#5f574f;--hot:#ff004d;--ok:#00e436;--sky:#29adff;--sun:#ffec27}
            *{box-sizing:border-box}
            html{background:var(--bg)}
            body{margin:0;background:var(--bg);color:var(--ink);font:15px/1.5 ui-monospace,"Cascadia Mono","DejaVu Sans Mono",Menlo,Consolas,monospace}
            main{max-width:1100px;margin:0 auto;padding:16px}
            header{display:flex;flex-wrap:wrap;gap:16px;align-items:center;margin:8px 0 20px}
            header svg{width:96px;height:96px;flex:none;image-rendering:pixelated}
            h1{font-size:28px;margin:0;letter-spacing:2px;text-transform:uppercase;text-shadow:3px 3px 0 #7e2553}
            h2{font-size:17px;margin:0 0 10px;text-transform:uppercase;letter-spacing:1px;color:var(--sun)}
            p{margin:6px 0}
            .sub{color:var(--dim);margin:4px 0 0}
            .grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(min(100%,420px),1fr));gap:20px}
            .panel{background:var(--panel);padding:16px;border:4px solid var(--ink);box-shadow:6px 6px 0 #000,inset -4px -4px 0 #0b1020;min-width:0}
            .wide{grid-column:1/-1}
            .chips{display:flex;flex-wrap:wrap;gap:10px;margin:0 0 20px}
            .chip{border:3px solid var(--ink);padding:6px 10px;background:#0b1020;box-shadow:4px 4px 0 #000}
            .chip b{display:block;font-size:22px;color:var(--sun)}
            .chip.bad b{color:var(--hot)}
            .chip.good b{color:var(--ok)}
            svg.fig{width:100%;height:auto;display:block;image-rendering:pixelated;shape-rendering:crispEdges}
            .tw{overflow-x:auto;max-width:100%}
            table{border-collapse:collapse;width:100%;font-size:13px}
            th,td{border-bottom:2px dashed var(--line);padding:4px 6px;text-align:right;white-space:nowrap}
            th:first-child,td:first-child{text-align:left}
            th{color:var(--sky)}
            .key{display:flex;flex-wrap:wrap;gap:8px 14px;font-size:12px;color:var(--dim);margin-top:8px}
            .sw{display:inline-block;width:12px;height:12px;border:2px solid var(--ink);vertical-align:-2px;margin-right:4px}
            .s0{background:#0b1020}.s1{background:#00e436}.s2{background:#ffec27}.s3{background:#ffa300}.s4{background:#ff004d}.s5{background:#ff77a8}
            footer{color:var(--dim);font-size:12px;margin:24px 0 8px}
            .warn{color:var(--hot)}
            .ph{display:none}
            @media (max-width:520px){.dk{display:none}.ph{display:block}h1{font-size:21px}header svg{width:64px;height:64px}main{padding:12px}.panel{padding:12px}}
            """;

    static String esc(String s) {
        StringBuilder b = new StringBuilder();
        for (char c : s.toCharArray()) {
            switch (c) {
                case '<' -> b.append("&lt;");
                case '>' -> b.append("&gt;");
                case '&' -> b.append("&amp;");
                case '"' -> b.append("&quot;");
                case '\'' -> b.append("&#39;");
                default -> b.append(c);
            }
        }
        return b.toString();
    }

    static String sha256b64(String s) {
        try {
            return Base64.getEncoder().encodeToString(MessageDigest.getInstance("SHA-256").digest(s.getBytes(StandardCharsets.UTF_8)));
        } catch (NoSuchAlgorithmException e) {
            throw new IllegalStateException("SHA-256 unavailable");
        }
    }

    static String f(String fmt, Object... a) { return String.format(Locale.ROOT, fmt, a); }

    /** Colour for a probability of being over the limit. */
    static String riskColour(double p) {
        if (p <= 0) return INK;
        if (p < 0.05) return GREEN;
        if (p < 0.2) return YELLOW;
        if (p < 0.5) return ORANGE;
        if (p < 0.8) return RED;
        return PINK;
    }

    /** Colour for a density against the limit. */
    static String densityColour(double k, double limit) {
        double r = k / limit;
        if (r < 0.4) return GREEN;
        if (r < 0.7) return YELLOW;
        if (r < 0.9) return ORANGE;
        if (r <= 1) return RED;
        return PINK;
    }

    static String render(Venue v, Model m, Enkf.Run run, Forecast fc, Meter.Plan p, Forecast fm, Egress.Result eg) {
        StringBuilder b = new StringBuilder(64_000);
        String csp = "default-src 'none'; style-src 'sha256-" + sha256b64(CSS) + "'; img-src 'none'; base-uri 'none'; form-action 'none'";
        b.append("<!doctype html>\n<html lang=\"en\"><head><meta charset=\"utf-8\">")
                .append("<meta name=\"viewport\" content=\"width=device-width,initial-scale=1\">")
                .append("<meta http-equiv=\"Content-Security-Policy\" content=\"").append(csp).append("\">")
                .append("<meta name=\"referrer\" content=\"no-referrer\">")
                .append("<title>Throngcast: ").append(esc(v.name)).append("</title><style>").append(CSS).append("</style></head><body><main>");
        b.append("<header>").append(logo()).append("<div><h1>Throngcast</h1><p class=\"sub\">").append(esc(v.name))
                .append(" · crowd nowcast at ").append(Render.clock(run.endTime)).append(" · ").append(run.members.length).append(" members · ")
                .append(run.analyses).append(" sensor reports</p></div></header>");
        int last = run.times.length - 1;
        int rz = fc.riskiestZone();
        b.append("<div class=\"chips\">");
        chip(b, "riskiest zone", esc(v.zones.get(rz).id()), "");
        chip(b, "P(over " + f("%.1f", v.limit) + " p/m²)", Main.pct(fc.pAny[rz]), fc.pAny[rz] > 0.1 ? "bad" : "good");
        if (p != null) chip(b, "with metering", Main.pct(p.pOverPlan), p.pOverPlan > p.target ? "bad" : "good");
        chip(b, "clear the site (p90)", Render.mmss(eg.p90), eg.p90 > eg.target ? "bad" : "good");
        b.append("</div><div class=\"grid\">");

        // nowcast pixel blocks
        b.append("<section class=\"panel\"><h2>Now: how full is each zone</h2>").append(zoneBlocks(v, m, run, last))
                .append("<div class=\"key\"><span><i class=\"sw s1\"></i>&lt;40% of limit</span><span><i class=\"sw s2\"></i>&lt;70%</span><span><i class=\"sw s3\"></i>&lt;90%</span><span><i class=\"sw s4\"></i>near</span><span><i class=\"sw s5\"></i>over</span></div>")
                .append("<p class=\"sub\">One square is 50 m²; lit squares show the estimated share of the limit.</p></section>");
        // nowcast table
        b.append("<section class=\"panel\"><h2>Estimated density</h2><div class=\"tw\"><table><tr><th>zone</th><th>p/m²</th><th>90% interval</th><th>LoS</th></tr>");
        for (int z = 0; z < m.nz; z++)
            b.append(f("<tr><td>%s</td><td>%.2f</td><td>%.2f–%.2f</td><td>%c</td></tr>", esc(v.zones.get(z).label()), run.mean[last][z], run.lo[last][z], run.hi[last][z], Diagram.fruinQueue(run.mean[last][z])));
        b.append("</table></div>");
        if (!run.rejected.isEmpty()) b.append("<p class=\"warn\">").append(run.rejected.size()).append(" reading(s) rejected by the quality check.</p>");
        b.append("</section>");
        // risk strips
        b.append("<section class=\"panel wide\"><h2>Chance of passing ").append(f("%.1f", v.limit)).append(" p/m², gates open</h2>")
                .append(strip(v, fc)).append(riskKey()).append("</section>");
        if (p != null && fm != null) {
            b.append("<section class=\"panel wide\"><h2>Same, with the metering plan</h2>").append(strip(v, fm)).append(riskKey()).append("</section>");
            b.append("<section class=\"panel\"><h2>Gate plan (people/min)</h2>").append(planBars(v, m, p, run.endTime))
                    .append(f("<p class=\"sub\">Held-out: P(over) %s open → %s planned (95%% bound %s); admits %.0f of %.0f.</p>",
                            Main.pct(p.pOverOpen), Main.pct(p.pOverPlan), Main.pct(p.cpUpper), p.admittedPlan, p.admittedOpen))
                    .append("</section>");
        }
        b.append("<section class=\"panel\"><h2>If we cleared the site now</h2>").append(exitBars(v, eg))
                .append(f("<p class=\"sub\">Median %s, 90th percentile %s; hand calculation %s.</p>", Render.mmss(eg.p50), Render.mmss(eg.p90), Render.mmss(eg.handCalc)))
                .append("</section>");
        // learned parameters
        b.append("<section class=\"panel wide\"><h2>What the counts taught the model</h2><div class=\"tw\"><table><tr><th>entrance</th><th>arrivals vs plan</th><th>90% interval</th><th>queue now</th></tr>");
        for (int g = 0; g < m.ng; g++) {
            double[] th = new double[run.members.length];
            double q = 0;
            for (int k = 0; k < th.length; k++) { th[k] = Math.exp(run.members[k][m.oT + g]); q += run.members[k][m.oQ + g]; }
            java.util.Arrays.sort(th);
            b.append(f("<tr><td>%s</td><td>×%.2f</td><td>%.2f–%.2f</td><td>%.0f</td></tr>", esc(v.entrances.get(g).id()), Stats.quantileSorted(th, 0.5),
                    Stats.quantileSorted(th, 0.05), Stats.quantileSorted(th, 0.95), q / th.length));
        }
        b.append("</table></div></section></div>");
        b.append("<footer>Throngcast is a planning aid, not a safety certificate: crowd safety decisions belong to trained crowd managers on site. ")
                .append("Model: pedestrian cell transmission (Weidmann diagram), ensemble Kalman filter, scenario linear programme, SFPE egress.</footer>");
        b.append("</main></body></html>\n");
        return b.toString();
    }

    static void chip(StringBuilder b, String label, String value, String cls) {
        b.append("<div class=\"chip ").append(cls).append("\">").append(esc(label)).append("<b>").append(value).append("</b></div>");
    }

    static String riskKey() {
        return "<div class=\"key\"><span><i class=\"sw s0\"></i>0</span><span><i class=\"sw s1\"></i>&lt;5%</span><span><i class=\"sw s2\"></i>&lt;20%</span>"
                + "<span><i class=\"sw s3\"></i>&lt;50%</span><span><i class=\"sw s4\"></i>&lt;80%</span><span><i class=\"sw s5\"></i>80%+</span></div>";
    }

    /** A pixel crowd logo: little 3×4 figures on a grid. */
    static String logo() {
        StringBuilder s = new StringBuilder("<svg viewBox=\"0 0 24 24\" aria-hidden=\"true\"><rect width=\"24\" height=\"24\" fill=\"" + INK + "\"/>");
        String[] cols = {YELLOW, PINK, BLUE, GREEN, ORANGE, PAPER};
        int c = 0;
        for (int row = 0; row < 3; row++)
            for (int col = 0; col < 4; col++) {
                int x = 2 + col * 5 + (row % 2) * 2, y = 3 + row * 7;
                if (x > 20) continue;
                String fill = cols[c++ % cols.length];
                s.append(f("<rect x=\"%d\" y=\"%d\" width=\"2\" height=\"2\" fill=\"%s\"/>", x, y, fill));
                s.append(f("<rect x=\"%d\" y=\"%d\" width=\"2\" height=\"3\" fill=\"%s\"/>", x, y + 2, fill));
            }
        return s.append("</svg>").toString();
    }

    /** Each zone as a block of 50 m² squares; lit share = density / limit. */
    static String zoneBlocks(Venue v, Model m, Enkf.Run run, int s) {
        int cols = 20, cell = 10, y = 0;
        StringBuilder body = new StringBuilder();
        for (int z = 0; z < m.nz; z++) {
            int cells = (int) Math.max(1, Math.min(400, Math.round(v.zones.get(z).area() / 50)));
            double k = run.mean[s][z];
            int lit = (int) Math.round(cells * Math.min(1, k / v.limit));
            String col = densityColour(k, v.limit);
            body.append(f("<text x=\"0\" y=\"%d\" fill=\"%s\" font-size=\"11\" font-family=\"monospace\">%s %.2f p/m²</text>", y + 10, PAPER, esc(v.zones.get(z).id()), k));
            y += 14;
            int rows = (cells + cols - 1) / cols;
            for (int i = 0; i < cells; i++) {
                int cx = (i % cols) * cell, cy = y + (i / cols) * cell;
                body.append(f("<rect x=\"%d\" y=\"%d\" width=\"%d\" height=\"%d\" fill=\"%s\"/>", cx, cy, cell - 2, cell - 2, i < lit ? col : GREY));
            }
            y += rows * cell + 8;
        }
        return f("<svg class=\"fig\" viewBox=\"0 0 %d %d\" role=\"img\" aria-label=\"zone occupancy blocks\">", cols * cell, y) + body + "</svg>";
    }

    /** Zones × time heat map of P(over limit), at most 72 columns. */
    /** Two renderings of the strip: a fine one for wide screens and a coarse one for phones (CSS picks). */
    static String strip(Venue v, Forecast fc) {
        return "<div class=\"dk\">" + strip(v, fc, 72) + "</div><div class=\"ph\">" + strip(v, fc, 24) + "</div>";
    }

    static String strip(Venue v, Forecast fc, int maxCols) {
        int steps = fc.times.length, cols = Math.min(maxCols, steps), cw = maxCols > 30 ? 10 : 14, ch = 16, label = 96;
        int h = v.nz() * ch + 24;
        StringBuilder s = new StringBuilder(f("<svg class=\"fig\" viewBox=\"0 0 %d %d\" role=\"img\" aria-label=\"risk over time by zone\">", label + cols * cw, h));
        for (int z = 0; z < v.nz(); z++) {
            String id = v.zones.get(z).id();
            s.append(f("<text x=\"0\" y=\"%d\" fill=\"%s\" font-size=\"12\" font-family=\"monospace\">%s</text>", z * ch + 12, PAPER, esc(id.length() > 12 ? id.substring(0, 12) : id)));
            for (int i = 0; i < cols; i++) {
                int a = (int) ((long) i * steps / cols), e = (int) Math.max(a + 1, (long) (i + 1) * steps / cols);
                double pr = 0;
                for (int t = a; t < e; t++) pr = Math.max(pr, fc.pOver[t][z]);
                s.append(f("<rect x=\"%d\" y=\"%d\" width=\"%d\" height=\"%d\" fill=\"%s\"/>", label + i * cw, z * ch + 1, cw - 2, ch - 3, pr <= 0 ? DARK : riskColour(pr)));
            }
        }
        int yb = v.nz() * ch + 18;
        s.append(f("<text x=\"%d\" y=\"%d\" fill=\"%s\" font-size=\"11\" font-family=\"monospace\">%s</text>", label, yb, LIGHT, Render.clock(fc.times[0])));
        s.append(f("<text x=\"%d\" y=\"%d\" fill=\"%s\" font-size=\"11\" font-family=\"monospace\" text-anchor=\"end\">%s</text>", label + cols * cw, yb, LIGHT, Render.clock(fc.times[steps - 1])));
        return s.append("</svg>").toString();
    }

    /** Per gate, a pixel bar per block: height = planned rate / capacity. */
    static String planBars(Venue v, Model m, Meter.Plan p, double t0) {
        int bw = 14, hgt = 60, gap = 24, label = 16;
        int width = Math.max(200, p.blocks * bw + 70);
        int h = m.ng * (hgt + gap);
        StringBuilder s = new StringBuilder(f("<svg class=\"fig\" viewBox=\"0 0 %d %d\" role=\"img\" aria-label=\"gate metering plan\">", width, h));
        for (int g = 0; g < m.ng; g++) {
            int y0 = g * (hgt + gap);
            double cap = v.entrances.get(g).capacity();
            s.append(f("<text x=\"0\" y=\"%d\" fill=\"%s\" font-size=\"10\" font-family=\"monospace\">%s (cap %.0f/min)</text>", y0 + 10, PAPER, esc(v.entrances.get(g).id()), cap * 60));
            for (int bk = 0; bk < p.blocks; bk++) {
                double u = p.blockRate[g * p.blocks + bk] / cap;
                int pix = (int) Math.round(u * (hgt - label) / 4.0) * 4;
                int x = bk * bw;
                s.append(f("<rect x=\"%d\" y=\"%d\" width=\"%d\" height=\"%d\" fill=\"%s\"/>", x, y0 + label, bw - 3, hgt - label, INK));
                if (pix > 0) s.append(f("<rect x=\"%d\" y=\"%d\" width=\"%d\" height=\"%d\" fill=\"%s\"/>", x, y0 + hgt - pix, bw - 3, pix, u >= 0.999 ? GREEN : u > 0 ? YELLOW : RED));
                else s.append(f("<rect x=\"%d\" y=\"%d\" width=\"%d\" height=\"4\" fill=\"%s\"/>", x, y0 + hgt - 4, bw - 3, RED));
            }
            s.append(f("<text x=\"%d\" y=\"%d\" fill=\"%s\" font-size=\"9\" font-family=\"monospace\">%s→</text>", p.blocks * bw + 4, y0 + hgt, LIGHT, Render.clock(t0)));
        }
        return s.append("</svg><p class=\"sub\">Green open, yellow metered, red closed; one bar per ")
                .append(Math.round(p.blockSteps * m.dt / 60)).append(" minutes.</p>").toString();
    }

    /** Flow time per exit as pixel bars against the target. */
    static String exitBars(Venue v, Egress.Result eg) {
        double max = eg.target;
        int n = 0;
        for (int l = 0; l < v.nl(); l++) if (v.links.get(l).isExit()) { max = Math.max(max, eg.exitTime[l]); n++; }
        int w = 150, row = 22, label = 80;
        StringBuilder s = new StringBuilder(f("<svg class=\"fig\" viewBox=\"0 0 %d %d\" role=\"img\" aria-label=\"exit flow times\">", label + w + 50, Math.max(1, n) * row + 14));
        int i = 0;
        for (int l = 0; l < v.nl(); l++) {
            if (!v.links.get(l).isExit()) continue;
            int y = i++ * row;
            int len = (int) Math.round(eg.exitTime[l] / max * w / 4.0) * 4;
            s.append(f("<text x=\"0\" y=\"%d\" fill=\"%s\" font-size=\"10\" font-family=\"monospace\">%s</text>", y + 12, PAPER, esc(v.links.get(l).id())));
            s.append(f("<rect x=\"%d\" y=\"%d\" width=\"%d\" height=\"14\" fill=\"%s\"/>", label, y + 2, Math.max(4, len), eg.exitTime[l] > eg.target ? RED : GREEN));
            s.append(f("<text x=\"%d\" y=\"%d\" fill=\"%s\" font-size=\"10\" font-family=\"monospace\">%s</text>", label + Math.max(4, len) + 4, y + 13, LIGHT, Render.mmss(eg.exitTime[l])));
        }
        int tx = label + (int) Math.round(eg.target / max * w);
        s.append(f("<rect x=\"%d\" y=\"0\" width=\"2\" height=\"%d\" fill=\"%s\"/>", tx, n * row + 4, YELLOW));
        s.append(f("<text x=\"%d\" y=\"%d\" fill=\"%s\" font-size=\"9\" font-family=\"monospace\" text-anchor=\"middle\">target</text>", tx, n * row + 13, YELLOW));
        return s.append("</svg>").toString();
    }
}
