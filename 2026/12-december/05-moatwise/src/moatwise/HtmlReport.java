package moatwise;

import java.util.List;
import java.util.Locale;

/**
 * One self-contained HTML page (no scripts or fonts fetched from anywhere): wetness cross-sections
 * with the critical slip circle, the factor of safety and tide through time, the water-mix curve and
 * the reliability breakdown. Every piece of text from the castle file is HTML-escaped.
 */
final class HtmlReport {
    private HtmlReport() {}

    static final String[] RAMP = {"#cce3fd", "#9dc8f7", "#6aabf1", "#338ced", "#2370cd", "#1757ac", "#0e3d7e"};

    static String build(Config c, int samples) {
        Analysis.Run run = Analysis.run(c, Analysis.Fidelity.NORMAL, Slope.Method.BISHOP);
        List<Reliability.Var> vars = Reliability.castleVars(c);
        Reliability.Form form = null;
        Reliability.Sampled is = null;
        if (!vars.isEmpty()) {
            Reliability.Castle ls = new Reliability.Castle(c, vars, Analysis.Fidelity.FAST, c.get("hours"));
            form = Reliability.form(vars, ls);
            is = Reliability.importance(vars, ls, form.u(), samples, 7);
        }
        List<Design.MixRow> mix = Design.mixTable(c.soil(), 13, Search.Options.FAST);
        double target = c.get("target_fs");
        Analysis.Point first = run.points().get(0);
        Analysis.Point worst = run.worst();

        StringBuilder b = new StringBuilder(64 * 1024);
        b.append("<!doctype html><html lang=\"en\"><head><meta charset=\"utf-8\">")
                .append("<meta name=\"viewport\" content=\"width=device-width,initial-scale=1\">")
                .append("<meta http-equiv=\"Content-Security-Policy\" content=\"default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'\">")
                .append("<title>Moatwise report</title><style>").append(CSS).append("</style></head><body><main>");
        b.append("<header><p class=\"kicker\">Moatwise sandcastle report</p><h1>").append(esc(c.name)).append("</h1>");
        b.append(String.format(Locale.ROOT, "<p class=\"lede\">%.0f cm tall, packed at %.0f%% water by volume, watched for %.0f hours of sun, wind and tide.</p>",
                c.profile.top() * 100, c.get("water") * 100, c.get("hours")));
        b.append("<div class=\"tiles\">");
        tile(b, "Weakest factor of safety", Render.fsText(worst.fs()).strip(),
                String.format(Locale.ROOT, "at %.1f h", worst.hours()), worst.fs() < 1 ? "bad" : worst.fs() < target ? "warn" : "good");
        String when = !Double.isNaN(run.collapseHours()) ? String.format(Locale.ROOT, "%.1f h", run.collapseHours())
                : "Stands";
        tile(b, "Expected collapse", when, !Double.isNaN(run.collapseHours()) ? "factor of safety below 1"
                : String.format(Locale.ROOT, "for all %.0f h", c.get("hours")), !Double.isNaN(run.collapseHours()) ? "bad" : "good");
        if (form != null) {
            tile(b, "Chance it falls", Main.pct(is.pf()), String.format(Locale.ROOT, "FORM %s, beta %.2f", Main.pct(form.pf()), form.beta()),
                    is.pf() > 0.1 ? "bad" : is.pf() > 0.01 ? "warn" : "good");
        }
        tile(b, "Best water to mix in", String.format(Locale.ROOT, "%.0f%%", c.soil().bestWater() * 100), "most suction stress", "");
        b.append("</div></header>");

        b.append("<section><h2>Inside the castle</h2><p class=\"note\">Each cell is shaded by how full its pores are with water: darker is wetter. The line is the critical slip circle, the sand above it is what would slide. The dashed line is the water table.</p><div class=\"pair\">");
        section(b, run.field(), first, String.format(Locale.ROOT, "Just built (0 h): factor of safety %s", Render.fsText(first.fs()).strip()));
        section(b, run.field(), worst, String.format(Locale.ROOT, "Weakest moment (%.1f h): factor of safety %s", worst.hours(), Render.fsText(worst.fs()).strip()));
        b.append("</div>");
        b.append("<div class=\"legend\"><span>dry</span>");
        for (String r : RAMP) b.append("<i style=\"background:").append(r).append("\"></i>");
        b.append("<span>saturated</span></div></section>");

        b.append("<section><h2>Through the afternoon</h2>");
        b.append(lineChart(run.points(), p -> Math.min(p.fs(), 5), "Factor of safety", target, true));
        b.append(lineChart(run.points(), p -> p.tide() * 100, "Tide (cm, relative to the beach)", Double.NaN, false));
        b.append("</section>");

        b.append("<section><h2>How much water?</h2><p class=\"note\">Capillary bridges between grains pull the sand together. Dry sand has none; drowned sand has none. The curve shows the tallest vertical wall that stands at each water content before any drying.</p>");
        b.append(mixChart(mix, c.get("water")));
        b.append("</section>");

        if (form != null) {
            b.append("<section><h2>What the risk hangs on</h2>");
            b.append(String.format(Locale.ROOT, "<p class=\"note\">The first-order reliability method found the most likely way the castle falls (reliability index %.2f, so about %s). Importance sampling around that point, %d runs, gives %s &plusmn; %s. Each bar is the share of the uncertainty that input carries.</p>",
                    form.beta(), Main.pct(form.pf()), is.samples(), Main.pct(is.pf()), Main.pct(is.stdError())));
            b.append("<div class=\"bars\">");
            for (int i = 0; i < vars.size(); i++) {
                double a2 = form.alpha()[i] * form.alpha()[i];
                Reliability.Var v = vars.get(i);
                b.append(String.format(Locale.ROOT, "<div class=\"bar\" data-tip=\"%s: mean %.3f, most likely at failure %.3f\"><span class=\"lab\">%s</span><span class=\"track\"><span class=\"fill\" style=\"width:%.1f%%\"></span></span><span class=\"val\">%.0f%%</span></div>",
                        esc(v.label()), v.mean(), form.x()[i], esc(v.label()), a2 * 100, a2 * 100));
            }
            b.append("</div></section>");
        }

        b.append("<section class=\"limits\"><h2>What this does not know</h2><ul>")
                .append("<li>The castle is a long wall seen end-on (plane strain): round towers are a little stronger than this says.</li>")
                .append("<li>Slip surfaces are circles. Real collapses can be flatter or crack open at the top first.</li>")
                .append("<li>Waves, footsteps, wind gusts and children are not modelled.</li>")
                .append("<li>Sand parameters are estimates; the reliability section shows which ones matter.</li></ul>")
                .append(String.format(Locale.ROOT, "<p class=\"note\">Water books closed to %.1e. Bishop's simplified method, 40 slices; Richards' equation on a %.0f mm grid.</p>",
                        run.massError(), run.field().h * 1000))
                .append("</section>");
        b.append("<div id=\"tip\" role=\"tooltip\"></div></main><script>").append(JS).append("</script></body></html>");
        return b.toString();
    }

    static void tile(StringBuilder b, String label, String value, String sub, String tone) {
        b.append("<div class=\"tile ").append(tone).append("\"><span class=\"tl\">").append(esc(label))
                .append("</span><span class=\"tv\">").append(esc(value)).append("</span><span class=\"ts\">")
                .append(esc(sub)).append("</span></div>");
    }

    static void section(StringBuilder b, Moisture f, Analysis.Point p, String title) {
        double w = f.nx * f.h;
        double hgt = f.ny * f.h;
        double scale = 600 / w;
        double vh = hgt * scale;
        double span = f.hyd.saturated() - f.hyd.residual();
        b.append("<figure><figcaption>").append(esc(title)).append("</figcaption>");
        b.append(String.format(Locale.ROOT, "<svg viewBox=\"0 0 600 %.1f\" role=\"img\" aria-label=\"%s\">", vh, esc(title)));
        double cw = f.h * scale + 0.3;
        for (int j = 0; j < f.ny; j++) {
            for (int i = 0; i < f.nx; i++) {
                int k = f.id(i, j);
                if (!f.soil[k]) continue;
                double se = (p.theta()[k] - f.hyd.residual()) / span;
                int idx = (int) Math.min(RAMP.length - 1, Math.max(0, Math.floor(se * RAMP.length)));
                b.append(String.format(Locale.ROOT, "<rect x=\"%.1f\" y=\"%.1f\" width=\"%.2f\" height=\"%.2f\" fill=\"%s\"/>",
                        i * f.h * scale, vh - (j + 1) * f.h * scale, cw, cw, RAMP[idx]));
            }
        }
        StringBuilder path = new StringBuilder("M");
        Profile pr = f.profile;
        for (int i = 0; i < pr.xs.length; i++) {
            path.append(String.format(Locale.ROOT, "%.1f %.1f ", (pr.xs[i] - f.x0) * scale, vh - (pr.ys[i] - f.y0) * scale));
            if (i < pr.xs.length - 1) path.append("L");
        }
        b.append("<path d=\"").append(path).append("\" class=\"outline\"/>");
        double ly = vh - (p.tide() - f.y0) * scale;
        if (ly > 0 && ly < vh) b.append(String.format(Locale.ROOT, "<line x1=\"0\" x2=\"600\" y1=\"%.1f\" y2=\"%.1f\" class=\"table\"/>", ly, ly));
        Slope.Circle c = p.circle();
        if (c != null) {
            StringBuilder arc = new StringBuilder();
            for (int s = 0; s <= 60; s++) {
                double x = c.xa() + (c.xb() - c.xa()) * s / 60;
                double y = Math.min(c.arc(x), pr.surface(x));
                arc.append(s == 0 ? "M" : "L").append(String.format(Locale.ROOT, "%.1f %.1f ", (x - f.x0) * scale, vh - (y - f.y0) * scale));
            }
            b.append("<path d=\"").append(arc).append("\" class=\"slip\" data-tip=\"")
                    .append(esc(String.format(Locale.ROOT, "Critical circle: factor of safety %.2f, radius %.0f cm", p.fs(), c.r() * 100)))
                    .append("\"/>");
        }
        b.append("</svg></figure>");
    }

    interface Value { double of(Analysis.Point p); }

    static String lineChart(List<Analysis.Point> pts, Value v, String title, double target, boolean refs) {
        double w = 640;
        double h = 220;
        double l = 48;
        double r = 28;
        double t = 16;
        double bt = 32;
        double tmax = pts.get(pts.size() - 1).hours();
        double lo = Double.POSITIVE_INFINITY;
        double hi = Double.NEGATIVE_INFINITY;
        for (Analysis.Point p : pts) { double y = v.of(p); if (Double.isFinite(y)) { lo = Math.min(lo, y); hi = Math.max(hi, y); } }
        if (refs) { lo = Math.min(lo, 0.8); hi = Math.max(hi, target * 1.1); lo = Math.max(0, lo); }
        if (hi - lo < 1e-6) { hi += 1; lo -= 1; }
        double pad = (hi - lo) * 0.08;
        lo -= pad;
        hi += pad;
        final double flo = lo;
        final double fhi = hi;
        java.util.function.DoubleUnaryOperator X = x -> l + (w - l - r) * x / Math.max(1e-9, tmax);
        java.util.function.DoubleUnaryOperator Y = y -> t + (h - t - bt) * (1 - (y - flo) / (fhi - flo));
        StringBuilder b = new StringBuilder();
        b.append("<figure class=\"chart\"><figcaption>").append(esc(title)).append("</figcaption>");
        b.append(String.format(Locale.ROOT, "<svg viewBox=\"0 0 %.0f %.0f\" role=\"img\" aria-label=\"%s\">", w, h, esc(title)));
        for (int k = 0; k <= 4; k++) {
            double y = lo + (hi - lo) * k / 4;
            b.append(String.format(Locale.ROOT, "<line x1=\"%.1f\" x2=\"%.1f\" y1=\"%.1f\" y2=\"%.1f\" class=\"grid\"/><text x=\"%.1f\" y=\"%.1f\" class=\"ax\" text-anchor=\"end\">%s</text>",
                    l, w - r, Y.applyAsDouble(y), Y.applyAsDouble(y), l - 6, Y.applyAsDouble(y) + 4,
                    String.format(Locale.ROOT, hi - lo > 8 ? "%.0f" : "%.2f", y)));
        }
        int hstep = Math.max(1, (int) Math.ceil(tmax / 12));
        for (int k = 0; k <= (int) tmax; k += hstep) {
            b.append(String.format(Locale.ROOT, "<text x=\"%.1f\" y=\"%.1f\" class=\"ax\" text-anchor=\"middle\">%d h</text>", X.applyAsDouble(k), h - 10, k));
        }
        if (refs) {
            b.append(String.format(Locale.ROOT, "<line x1=\"%.1f\" x2=\"%.1f\" y1=\"%.1f\" y2=\"%.1f\" class=\"ref bad\"/><text x=\"%.1f\" y=\"%.1f\" class=\"ax\" text-anchor=\"end\">collapse (1.0)</text>",
                    l, w - r, Y.applyAsDouble(1), Y.applyAsDouble(1), w - r - 4, Y.applyAsDouble(1) + 15));
            b.append(String.format(Locale.ROOT, "<line x1=\"%.1f\" x2=\"%.1f\" y1=\"%.1f\" y2=\"%.1f\" class=\"ref\"/><text x=\"%.1f\" y=\"%.1f\" class=\"ax\" text-anchor=\"end\">target (%.2f)</text>",
                    l, w - r, Y.applyAsDouble(target), Y.applyAsDouble(target), w - r - 4, Y.applyAsDouble(target) + 15, target));
        }
        StringBuilder d = new StringBuilder();
        for (Analysis.Point p : pts) {
            double y = v.of(p);
            if (!Double.isFinite(y)) continue;
            d.append(d.length() == 0 ? "M" : "L").append(String.format(Locale.ROOT, "%.1f %.1f ", X.applyAsDouble(p.hours()), Y.applyAsDouble(y)));
        }
        b.append("<path d=\"").append(d).append("\" class=\"series\"/>");
        for (Analysis.Point p : pts) {
            double y = v.of(p);
            if (!Double.isFinite(y)) continue;
            b.append(String.format(Locale.ROOT, "<circle cx=\"%.1f\" cy=\"%.1f\" r=\"4\" class=\"dot\"/><rect x=\"%.1f\" y=\"%.1f\" width=\"%.1f\" height=\"%.1f\" class=\"hit\" data-tip=\"%.1f h: %.2f\"/>",
                    X.applyAsDouble(p.hours()), Y.applyAsDouble(y), X.applyAsDouble(p.hours()) - 10, t, 20.0, h - t - bt, p.hours(), y));
        }
        b.append("</svg></figure>");
        return b.toString();
    }

    static String mixChart(List<Design.MixRow> rows, double planned) {
        double w = 640;
        double h = 240;
        double l = 48;
        double r = 28;
        double t = 16;
        double bt = 36;
        double xlo = rows.get(0).water();
        double xhi = rows.get(rows.size() - 1).water();
        double ymax = 0;
        for (Design.MixRow m : rows) ymax = Math.max(ymax, m.tallestWall() * 100);
        ymax = Math.max(1, ymax * 1.1);
        final double fy = ymax;
        java.util.function.DoubleUnaryOperator X = x -> l + (w - l - r) * (x - xlo) / (xhi - xlo);
        java.util.function.DoubleUnaryOperator Y = y -> t + (h - t - bt) * (1 - y / fy);
        StringBuilder b = new StringBuilder("<figure class=\"chart\"><figcaption>Tallest vertical wall (cm) by water content</figcaption>");
        b.append(String.format(Locale.ROOT, "<svg viewBox=\"0 0 %.0f %.0f\" role=\"img\" aria-label=\"Tallest wall by water content\">", w, h));
        for (int k = 0; k <= 4; k++) {
            double y = ymax * k / 4;
            b.append(String.format(Locale.ROOT, "<line x1=\"%.1f\" x2=\"%.1f\" y1=\"%.1f\" y2=\"%.1f\" class=\"grid\"/><text x=\"%.1f\" y=\"%.1f\" class=\"ax\" text-anchor=\"end\">%.0f</text>",
                    l, w - r, Y.applyAsDouble(y), Y.applyAsDouble(y), l - 6, Y.applyAsDouble(y) + 4, y));
        }
        for (int k = 0; k < rows.size(); k += 2) {
            double x = rows.get(k).water();
            b.append(String.format(Locale.ROOT, "<text x=\"%.1f\" y=\"%.1f\" class=\"ax\" text-anchor=\"middle\">%.0f%%</text>", X.applyAsDouble(x), h - 14, x * 100));
        }
        if (planned >= xlo && planned <= xhi) {
            b.append(String.format(Locale.ROOT, "<line x1=\"%.1f\" x2=\"%.1f\" y1=\"%.1f\" y2=\"%.1f\" class=\"ref\"/><text x=\"%.1f\" y=\"%.1f\" class=\"ax\">your mix</text>",
                    X.applyAsDouble(planned), X.applyAsDouble(planned), t, h - bt, X.applyAsDouble(planned) + 5, t + 12));
        }
        StringBuilder d = new StringBuilder();
        for (Design.MixRow m : rows) d.append(d.length() == 0 ? "M" : "L").append(String.format(Locale.ROOT, "%.1f %.1f ", X.applyAsDouble(m.water()), Y.applyAsDouble(m.tallestWall() * 100)));
        b.append("<path d=\"").append(d).append("\" class=\"series\"/>");
        for (Design.MixRow m : rows) {
            b.append(String.format(Locale.ROOT, "<circle cx=\"%.1f\" cy=\"%.1f\" r=\"4\" class=\"dot\"/><rect x=\"%.1f\" y=\"%.1f\" width=\"24\" height=\"%.1f\" class=\"hit\" data-tip=\"%.1f%% water: cohesion %.0f Pa, wall %.1f cm\"/>",
                    X.applyAsDouble(m.water()), Y.applyAsDouble(m.tallestWall() * 100), X.applyAsDouble(m.water()) - 12, t, h - t - bt,
                    m.water() * 100, m.cohesion(), m.tallestWall() * 100));
        }
        b.append("</svg></figure>");
        return b.toString();
    }

    static String esc(String s) {
        StringBuilder b = new StringBuilder(s.length());
        for (char ch : s.toCharArray()) {
            switch (ch) {
                case '&' -> b.append("&amp;");
                case '<' -> b.append("&lt;");
                case '>' -> b.append("&gt;");
                case '"' -> b.append("&quot;");
                case '\'' -> b.append("&#39;");
                default -> b.append(ch);
            }
        }
        return b.toString();
    }

    static final String CSS = """
            :root{--page:#f9f9f9;--surface:#ffffff;--ink:#191919;--ink2:#666666;--line:#e3e3e3;--series:#257de0;--bad:#dc3c3d;--warn:#b77900;--good:#0a7d1c;--slip:#f47230}
            @media (prefers-color-scheme:dark){:root{--page:#0b0b0b;--surface:#191919;--ink:#efefef;--ink2:#9c9c9c;--line:#333;--series:#338ced;--bad:#eb6263;--warn:#fbb315;--good:#0aac23;--slip:#e76624}}
            *{box-sizing:border-box}body{margin:0;background:var(--page);color:var(--ink);font:16px/1.5 system-ui,-apple-system,Segoe UI,sans-serif}
            main{max-width:980px;margin:0 auto;padding:24px 16px 64px}
            .kicker{margin:0;color:var(--ink2);font-size:13px;letter-spacing:.08em;text-transform:uppercase}
            h1{margin:4px 0 8px;font-size:clamp(26px,5vw,40px);line-height:1.15}h2{font-size:20px;margin:0 0 6px}
            .lede{color:var(--ink2);margin:0 0 20px}.note{color:var(--ink2);font-size:14px;margin:0 0 14px}
            .tiles{display:grid;grid-template-columns:repeat(auto-fit,minmax(190px,1fr));gap:12px}
            .tile{background:var(--surface);border:1px solid var(--line);border-radius:12px;padding:14px 16px;display:flex;flex-direction:column;gap:2px;border-top:4px solid var(--line)}
            .tile.good{border-top-color:var(--good)}.tile.warn{border-top-color:var(--warn)}.tile.bad{border-top-color:var(--bad)}
            .tl{font-size:13px;color:var(--ink2)}.tv{font-size:28px;font-weight:650}.ts{font-size:13px;color:var(--ink2)}
            section{background:var(--surface);border:1px solid var(--line);border-radius:14px;padding:18px;margin-top:18px}
            .pair{display:grid;grid-template-columns:repeat(auto-fit,minmax(300px,1fr));gap:16px}
            figure{margin:0;min-width:0}figcaption{font-size:14px;font-weight:600;margin-bottom:6px}svg{width:100%;height:auto;display:block}
            .chart{margin-top:10px}.outline{fill:none;stroke:var(--ink2);stroke-width:1.5}.table{stroke:var(--series);stroke-width:1.5;stroke-dasharray:6 4}
            .slip{fill:none;stroke:var(--slip);stroke-width:3;stroke-linecap:round}
            .grid{stroke:var(--line);stroke-width:1}.ax{fill:var(--ink2);font-size:12px}
            .series{fill:none;stroke:var(--series);stroke-width:2;stroke-linejoin:round}.dot{fill:var(--series);stroke:var(--surface);stroke-width:2}
            .ref{stroke:var(--ink2);stroke-dasharray:4 4}.ref.bad{stroke:var(--bad)}.hit{fill:transparent}
            .legend{display:flex;align-items:center;gap:4px;margin-top:10px;font-size:13px;color:var(--ink2)}.legend i{width:26px;height:12px;display:inline-block}
            .legend span{margin:0 6px}
            .bars{display:flex;flex-direction:column;gap:8px}.bar{display:grid;grid-template-columns:minmax(120px,220px) 1fr 44px;gap:10px;align-items:center;font-size:14px}
            .track{background:var(--line);height:12px;border-radius:6px;overflow:hidden}.fill{display:block;height:100%;background:var(--series);border-radius:0 4px 4px 0}
            .val{text-align:right;font-variant-numeric:tabular-nums}
            .limits ul{margin:0 0 10px;padding-left:20px;color:var(--ink2)}
            #tip{position:fixed;pointer-events:none;background:var(--ink);color:var(--surface);font-size:13px;padding:6px 9px;border-radius:6px;opacity:0;transition:opacity .1s;max-width:260px}
            @media (max-width:520px){.ax{font-size:21px}.bar{grid-template-columns:1fr 44px}.bar .track{grid-column:1/3;grid-row:2}}
            """;

    static final String JS = """
            (function(){var tip=document.getElementById('tip');
            document.addEventListener('pointermove',function(e){var t=e.target.closest&&e.target.closest('[data-tip]');
            if(!t){tip.style.opacity=0;return;}tip.textContent=t.getAttribute('data-tip');
            var x=Math.min(e.clientX+14,window.innerWidth-tip.offsetWidth-8);tip.style.left=x+'px';tip.style.top=(e.clientY+14)+'px';tip.style.opacity=1;});})();
            """;
}
