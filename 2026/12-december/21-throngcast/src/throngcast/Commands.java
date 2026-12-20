package throngcast;

import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;

import static throngcast.Render.f;

/** Text reports for each command. */
final class Commands {
    private Commands() { }

    static String check(Venue v) {
        StringBuilder b = new StringBuilder();
        b.append(f("%s: %d zones, %d entrances, %d links and exits, %d sensors; step %.0f s, limit %.1f p/m²%n%n",
                v.name, v.nz(), v.ng(), v.nl(), v.sensors.size(), v.step, v.limit));
        List<String[]> rows = new ArrayList<>();
        double people = 0;
        for (Venue.Zone z : v.zones) {
            double k = z.start() / z.area();
            people += z.start();
            rows.add(new String[]{z.id(), z.label(), f("%.0f", z.area()), f("%.0f", z.start()), f("%.2f", k),
                String.valueOf(Diagram.fruinQueue(k)), f("%.0f", v.limit * z.area()), f("%.0f", z.dwell() / 60)});
        }
        b.append(Render.table(new String[]{"zone", "label", "m²", "start", "p/m²", "LoS", "people at limit", "dwell min"}, rows));
        rows.clear();
        for (Venue.Entrance e : v.entrances) {
            double peak = Arrays.stream(e.rates()).max().orElse(0);
            rows.add(new String[]{e.id(), "entrance", v.zones.get(e.to()).id(), f("%.1f", e.capacity() * 60), f("%.1f", peak * 60), f("%.0f", e.queue())});
        }
        for (Venue.Link l : v.links)
            rows.add(new String[]{l.id(), l.isExit() ? "exit" : "link", v.zones.get(l.from()).id() + " > " + (l.isExit() ? "outside" : v.zones.get(l.to()).id()),
                f("%.1f", l.width() * Diagram.QMAX * 60), "-", "-"});
        b.append('\n').append(Render.table(new String[]{"name", "kind", "where", "capacity/min", "peak arrivals/min", "queue"}, rows));
        double w = 0;
        for (Venue.Link l : v.links) if (l.isExit()) w += l.width();
        b.append(f("%nWeidmann capacity %.2f p/(m·s) at %.2f p/m²; SFPE maximum specific flow %.3f p/(m·s).%n", Diagram.QMAX, Diagram.KCRIT, Diagram.sfpeMaxFlow()));
        if (w > 0) b.append(f("Hand egress calculation at the start: %.0f people through %.1f m of exits = %s (flow time only).%n",
                people, w, Render.mmss(people / (w * Diagram.sfpeMaxFlow()))));
        for (String s : v.warnings()) b.append("warning: ").append(s).append('\n');
        return b.toString();
    }

    static String simulated(Venue v, Model m, Twin tw) {
        StringBuilder b = new StringBuilder(f("simulated %s of a hidden event: %d reports%n", Render.clock(tw.until), tw.reports.size()));
        List<String[]> rows = new ArrayList<>();
        for (int z = 0; z < m.nz; z++) {
            double peak = 0;
            int at = 0;
            for (int s = 0; s < tw.density.length; s++) if (tw.density[s][z] > peak) { peak = tw.density[s][z]; at = s; }
            rows.add(new String[]{v.zones.get(z).id(), f("%.2f", peak), Render.clock(at * m.dt), f("%.2f", tw.density[tw.density.length - 1][z]),
                f("%.0f", Math.exp(tw.params[m.oD + z]) / 60)});
        }
        b.append(Render.table(new String[]{"zone", "true peak p/m²", "at", "at end", "true dwell min"}, rows));
        for (int g = 0; g < m.ng; g++) b.append(f("entrance %s: true arrival multiplier %.2f%n", v.entrances.get(g).id(), Math.exp(tw.params[m.oT + g])));
        return b.toString();
    }

    static String nowcast(Venue v, Model m, Enkf.Run run) {
        int s = run.times.length - 1;
        StringBuilder b = new StringBuilder(f("Nowcast at %s from %d analyses (%d readings used, %d members)%n%n",
                Render.clock(run.endTime), run.analyses, run.readingsUsed, run.members.length));
        List<String[]> rows = new ArrayList<>();
        for (int z = 0; z < m.nz; z++) {
            double[] dw = new double[run.members.length];
            for (int k = 0; k < dw.length; k++) dw[k] = Math.exp(run.members[k][m.oD + z]) / 60;
            Arrays.sort(dw);
            double ppl = run.mean[s][z] * v.zones.get(z).area();
            rows.add(new String[]{v.zones.get(z).id(), f("%.0f", ppl), f("%.2f", run.mean[s][z]), f("%.2f-%.2f", run.lo[s][z], run.hi[s][z]),
                String.valueOf(Diagram.fruinQueue(run.mean[s][z])), Render.bar(run.mean[s][z] / v.limit, 20),
                f("%.0f (%.0f-%.0f)", Stats.quantileSorted(dw, 0.5), Stats.quantileSorted(dw, 0.05), Stats.quantileSorted(dw, 0.95))});
        }
        b.append(Render.table(new String[]{"zone", "people", "p/m²", "90% interval", "LoS", "share of limit", "dwell min"}, rows));
        rows.clear();
        for (int g = 0; g < m.ng; g++) {
            double[] th = new double[run.members.length];
            double q = 0;
            for (int k = 0; k < th.length; k++) { th[k] = Math.exp(run.members[k][m.oT + g]); q += run.members[k][m.oQ + g]; }
            Arrays.sort(th);
            rows.add(new String[]{v.entrances.get(g).id(), f("%.2f", Stats.quantileSorted(th, 0.5)),
                f("%.2f-%.2f", Stats.quantileSorted(th, 0.05), Stats.quantileSorted(th, 0.95)), f("%.0f", q / th.length)});
        }
        if (!rows.isEmpty()) b.append('\n').append(Render.table(new String[]{"entrance", "arrivals vs plan", "90% interval", "queue now"}, rows));
        if (run.rejected.isEmpty()) b.append("\nQuality check: every reading was consistent with the model.\n");
        else {
            b.append(f("%nQuality check: %d reading(s) rejected as gross errors:%n", run.rejected.size()));
            for (String r : run.rejected.subList(0, Math.min(10, run.rejected.size()))) b.append("  ").append(r).append('\n');
            if (run.rejected.size() > 10) b.append(f("  ... and %d more%n", run.rejected.size() - 10));
        }
        return b.toString();
    }

    static String forecast(Venue v, Model m, Forecast fc) {
        StringBuilder b = new StringBuilder(f("Forecast from %s to %s (%d members)%n%n", Render.clock(fc.t0), Render.clock(fc.times[fc.times.length - 1]), fc.peakDensity.length));
        b.append(Render.strip(v, fc, 60)).append('\n');
        List<String[]> rows = new ArrayList<>();
        for (int z = 0; z < m.nz; z++)
            rows.add(new String[]{v.zones.get(z).id(), Main.pct(fc.pAny[z]), Render.clock(fc.firstMedian[z]), f("%.2f", fc.peakP50[z]), f("%.2f", fc.peakP90[z]),
                String.valueOf(Diagram.fruinQueue(fc.peakP90[z]))});
        b.append(Render.table(new String[]{"zone", "P(over limit)", "median first crossing", "peak p50", "peak p90", "LoS p90"}, rows));
        int last = fc.times.length - 1;
        for (int g = 0; g < m.ng; g++) b.append(f("queue outside %s: %.0f now, %.0f at the end%n", v.entrances.get(g).id(), fc.queue[0][g], fc.queue[last][g]));
        return b.toString();
    }

    static String meter(Venue v, Model m, Meter.Plan p, double t0) {
        StringBuilder b = new StringBuilder(f("Gate metering plan from %s, %d-minute blocks, target P(any zone over %.1f p/m²) <= %s%n%n",
                Render.clock(t0), Math.round(p.blockSteps * m.dt / 60), v.limit, Main.pct(p.target)));
        String[] head = new String[m.ng + 1];
        head[0] = "block";
        for (int g = 0; g < m.ng; g++) head[g + 1] = v.entrances.get(g).id() + " /min";
        List<String[]> rows = new ArrayList<>();
        for (int bk = 0; bk < p.blocks; bk++) {
            String[] r = new String[m.ng + 1];
            r[0] = Render.clock(t0 + bk * p.blockSteps * m.dt);
            for (int g = 0; g < m.ng; g++) {
                double u = p.blockRate[g * p.blocks + bk], cap = v.entrances.get(g).capacity();
                r[g + 1] = u >= cap - 1e-6 ? f("open (%.0f)", cap * 60) : u < 1e-6 ? "closed" : f("%.0f", u * 60);
            }
            rows.add(r);
        }
        b.append(Render.table(head, rows));
        b.append(f("%nHeld-out check with the full model (%d members):%n", p.validationScenarios));
        b.append(f("  gates open            P(over) %s, admits %.0f people%n", Main.pct(p.pOverOpen), p.admittedOpen));
        b.append(f("  this plan             P(over) %s (95%% upper bound %s), admits %.0f people%n", Main.pct(p.pOverPlan), Main.pct(p.cpUpper), p.admittedPlan));
        b.append(f("  every gate shut       P(over) %s  <- the part no gate can fix%n", Main.pct(p.pOverClosed)));
        b.append(f("Design: %d scenarios (%d already over with gates shut, left out), %d decisions, %d cutting-plane rounds, %d LP rows, back-off %.0f%%.%n",
                p.designScenarios, p.unavoidable, m.ng * p.blocks, p.rounds, p.rows, 100 * p.backoff));
        b.append(f("Scenario-approach guarantee for the linear model: violation probability <= %s with confidence 99.9%%.%n", Main.pct(p.epsGuarantee)));
        if (p.pOverPlan > p.target && p.pOverPlan > p.pOverClosed)
            b.append("warning: no back-off reached the target; open more exits or reduce the crowd by other means.\n");
        return b.toString();
    }

    static String egress(Venue v, Egress.Result r) {
        StringBuilder b = new StringBuilder(f("Clearing the site now (everyone to the nearest exit):%n"));
        b.append(f("  median %s, 90th percentile %s, chance over the %s target %s%n", Render.mmss(r.p50), Render.mmss(r.p90), Render.mmss(r.target), Main.pct(r.pOverTarget)));
        b.append(f("  hand calculation (all exits at SFPE maximum flow, no travel): %s%n", Render.mmss(r.handCalc)));
        if (r.trapped > 0) b.append(f("  warning: in %d members people are in zones with no route out%n", r.trapped));
        List<String[]> rows = new ArrayList<>();
        for (int z = 0; z < v.nz(); z++)
            rows.add(new String[]{v.zones.get(z).id(), r.nextLink[z] < 0 ? "none" : v.links.get(r.nextLink[z]).id(),
                Double.isInfinite(r.distance[z]) ? "-" : f("%.0f", r.distance[z])});
        b.append('\n').append(Render.table(new String[]{"zone", "leaves by", "metres to exit"}, rows));
        rows.clear();
        int worst = -1;
        for (int l = 0; l < v.nl(); l++) {
            if (!v.links.get(l).isExit()) continue;
            if (worst < 0 || r.exitTime[l] > r.exitTime[worst]) worst = l;
            rows.add(new String[]{v.links.get(l).id(), f("%.1f", v.links.get(l).width()), f("%.0f", r.exitLoad[l]), Render.mmss(r.exitTime[l])});
        }
        b.append('\n').append(Render.table(new String[]{"exit", "width m", "people routed", "flow time"}, rows));
        if (worst >= 0 && r.exitTime[worst] > 1.5 * r.handCalc)
            b.append(f("%nBottleneck: %s takes %.1fx the all-exits hand calculation. Steward people towards other exits.%n",
                    v.links.get(worst).id(), r.exitTime[worst] / r.handCalc));
        return b.toString();
    }

    static String sensors(Venue v, List<Sensors.Choice> best, int zone) {
        StringBuilder b = new StringBuilder(f("Best new sensors for forecasting the peak density in %s (riskiest zone):%n%n", v.zones.get(zone).id()));
        List<String[]> rows = new ArrayList<>();
        for (Sensors.Choice c : best) {
            StringBuilder s = new StringBuilder();
            for (Sensors.Candidate cd : c.picks()) s.append(s.length() > 0 ? " + " : "").append(cd.label());
            rows.add(new String[]{String.valueOf(c.picks().size()), s.toString(), Main.pct(c.fraction())});
        }
        b.append(Render.table(new String[]{"n", "sensors", "variance cut"}, rows));
        return b.toString();
    }

    static String validation(Venue v, Validation.Summary s) {
        StringBuilder b = new StringBuilder(f("Twin experiments on %s: %d hidden events, %d members each (mean ± standard error)%n%n", v.name, s.runs, s.members));
        List<String[]> rows = new ArrayList<>();
        rows.add(new String[]{"density RMSE (p/m²)", Validation.fmt(s.rmseEnkf, ""), Validation.fmt(s.rmseOpen, "")});
        rows.add(new String[]{"90% interval coverage", Validation.fmt(s.coverEnkf, ""), Validation.fmt(s.coverOpen, "")});
        rows.add(new String[]{"CRPS now (p/m²)", Validation.fmt(s.crpsEnkf, ""), Validation.fmt(s.crpsOpen, "")});
        rows.add(new String[]{"peak CRPS, next horizon", Validation.fmt(s.peakCrpsEnkf, ""), Validation.fmt(s.peakCrpsOpen, "")});
        rows.add(new String[]{"Brier, crossing in horizon", Validation.fmt(s.brierEnkf, ""), Validation.fmt(s.brierOpen, "")});
        b.append(Render.table(new String[]{"metric", "with counts (EnKF)", "without (open loop)"}, rows));
        b.append(f("%nClimatological Brier (always the base rate): %.3f; zone-horizons that crossed: %d%n", s.brierClim[0], s.crossings));
        b.append(f("Arrival multipliers inside the 90%% posterior interval: %s%n", Validation.fmt(s.thetaCover, "")));
        if (s.meterRuns > 0)
            b.append(f("Metering applied to the hidden truth: over the limit in %d/%d events with gates open, %d/%d with the plan (%.1f s per plan)%n",
                    s.overOpenTruth, s.meterRuns, s.overMeterTruth, s.meterRuns, s.meterSeconds / s.meterRuns));
        return b.toString();
    }
}
