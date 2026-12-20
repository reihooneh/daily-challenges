package throngcast;

import java.util.ArrayDeque;
import java.util.Arrays;
import java.util.PriorityQueue;

/**
 * "If we had to clear the site now, how long would it take?" For every ensemble member, everyone heads for
 * the nearest exit (Dijkstra on link lengths), doorways pass at most the SFPE maximum specific flow, crowded
 * zones accept less (Weidmann congested branch), and the site is clear when nobody is left. The clearance
 * time is the larger of this flow time and the walking time from the farthest occupied zone, as in the
 * hydraulic model's "travel time or flow time, whichever governs" (SFPE Handbook, ch. 64).
 */
final class Egress {
    private Egress() { }

    /** Result per member and summary. */
    static final class Result {
        double[] clearance;       // seconds per member (Infinity if people are trapped)
        double p50, p90, pOverTarget, target, handCalc;
        int trapped;
        int[] nextLink;           // per zone, the link it evacuates by (-1 if none)
        double[] distance;        // per zone, metres to the nearest exit
        double[] exitLoad;        // per link (exits only), mean people routed to it
        double[] exitTime;        // per link (exits only), flow time of that load at SFPE maximum flow
    }

    /** The exit each zone's evacuation route ends at (-1 if none). */
    static int[] exitOf(Venue v, int[] next) {
        int[] e = new int[v.nz()];
        for (int z = 0; z < v.nz(); z++) {
            int cur = z, hops = 0;
            e[z] = -1;
            while (next[cur] >= 0 && hops++ <= v.nz()) {
                Venue.Link l = v.links.get(next[cur]);
                if (l.isExit()) { e[z] = next[cur]; break; }
                cur = l.to();
            }
        }
        return e;
    }

    /** Minimum number of links from each zone to an exit (-1 if none), by breadth-first search backwards. */
    static int[] hopsToExit(Venue v) {
        int[] h = new int[v.nz()];
        Arrays.fill(h, -1);
        ArrayDeque<Integer> q = new ArrayDeque<>();
        for (Venue.Link l : v.links) if (l.isExit() && h[l.from()] < 0) { h[l.from()] = 1; q.add(l.from()); }
        while (!q.isEmpty()) {
            int z = q.poll();
            for (Venue.Link l : v.links) if (!l.isExit() && l.to() == z && h[l.from()] < 0) { h[l.from()] = h[z] + 1; q.add(l.from()); }
        }
        return h;
    }

    /** Dijkstra from the exits over reversed links: distance to the nearest exit and the first link to take. */
    static double[] distances(Venue v, int[] next) {
        double[] d = new double[v.nz()];
        Arrays.fill(d, Double.POSITIVE_INFINITY);
        Arrays.fill(next, -1);
        PriorityQueue<double[]> pq = new PriorityQueue<>((a, b) -> Double.compare(a[0], b[0]));
        for (int l = 0; l < v.nl(); l++) {
            Venue.Link ln = v.links.get(l);
            if (ln.isExit() && ln.length() < d[ln.from()]) { d[ln.from()] = ln.length(); next[ln.from()] = l; pq.add(new double[]{d[ln.from()], ln.from()}); }
        }
        while (!pq.isEmpty()) {
            double[] top = pq.poll();
            int z = (int) top[1];
            if (top[0] > d[z]) continue;
            for (int l = 0; l < v.nl(); l++) {
                Venue.Link ln = v.links.get(l);
                if (ln.isExit() || ln.to() != z) continue;
                double nd = d[z] + ln.length();
                if (nd < d[ln.from()]) { d[ln.from()] = nd; next[ln.from()] = l; pq.add(new double[]{nd, ln.from()}); }
            }
        }
        return d;
    }

    /** Clearance time (s) for one state; Infinity if anyone is in a zone with no route out. */
    static double clear(Venue v, double[] n0, int[] next, double[] dist, double dt) {
        int nz = v.nz();
        double[] n = n0.clone();
        double walk = 0;
        for (int z = 0; z < nz; z++) {
            if (n[z] < 0.5) continue;
            if (next[z] < 0) return Double.POSITIVE_INFINITY;
            walk = Math.max(walk, dist[z] / Math.max(0.3, Diagram.speed(n[z] / v.zones.get(z).area())));
        }
        double fs = Diagram.sfpeMaxFlow();
        double t = 0;
        double inside = Arrays.stream(n).sum();
        for (int s = 0; s < 200_000 && inside > 1e-6; s++) {
            double[] flow = new double[nz];
            double[] in = new double[nz];
            for (int z = 0; z < nz; z++) {
                if (n[z] <= 0) continue;
                Venue.Link ln = v.links.get(next[z]);
                double cap = ln.width() * fs * dt;
                if (!ln.isExit()) cap *= Diagram.supply(n[ln.to()] / v.zones.get(ln.to()).area()) / Diagram.QMAX;
                flow[z] = Math.min(n[z], cap);
                if (!ln.isExit()) in[ln.to()] += flow[z];
            }
            for (int z = 0; z < nz; z++) {
                double room = Math.max(0, 0.999 * Diagram.KMAX * v.zones.get(z).area() - n[z]);
                if (in[z] > room) {
                    double sc = room / in[z];
                    for (int y = 0; y < nz; y++) if (next[y] >= 0 && v.links.get(next[y]).to() == z) flow[y] *= sc;
                }
            }
            double out = 0;
            double[] nn = n.clone();
            for (int z = 0; z < nz; z++) {
                if (flow[z] == 0) continue;
                Venue.Link ln = v.links.get(next[z]);
                nn[z] -= flow[z];
                if (ln.isExit()) out += flow[z]; else nn[ln.to()] += flow[z];
            }
            if (out >= inside - 1e-6) { t += dt * inside / out; inside = 0; break; }
            n = nn;
            inside -= out;
            t += dt;
        }
        if (inside > 1e-6) return Double.POSITIVE_INFINITY;
        return Math.max(t, walk);
    }

    static Result run(Model m, double[][] ens, double target, Deadline dl) {
        Venue v = m.v;
        Result r = new Result();
        r.target = target;
        r.nextLink = new int[v.nz()];
        r.distance = distances(v, r.nextLink);
        r.clearance = new double[ens.length];
        double dt = Math.min(5, m.dt);
        int over = 0;
        for (int k = 0; k < ens.length; k++) {
            double[] n0 = Arrays.copyOfRange(ens[k], m.oN, m.oN + m.nz);
            r.clearance[k] = clear(v, n0, r.nextLink, r.distance, dt);
            if (Double.isInfinite(r.clearance[k])) r.trapped++;
            if (r.clearance[k] > target) over++;
            if (dl != null) dl.check();
        }
        double[] s = r.clearance.clone();
        Arrays.sort(s);
        r.p50 = Stats.quantileSorted(s, 0.5);
        r.p90 = Stats.quantileSorted(s, 0.9);
        r.pOverTarget = (double) over / ens.length;
        // hand calculation: everyone through all exits at once at the SFPE maximum specific flow
        double w = 0, people = 0;
        for (Venue.Link l : v.links) if (l.isExit()) w += l.width();
        for (double[] x : ens) for (int z = 0; z < m.nz; z++) people += x[m.oN + z];
        people /= ens.length;
        r.handCalc = w > 0 ? people / (w * Diagram.sfpeMaxFlow()) : Double.POSITIVE_INFINITY;
        int[] ex = exitOf(v, r.nextLink);
        r.exitLoad = new double[v.nl()];
        r.exitTime = new double[v.nl()];
        for (double[] x : ens) for (int z = 0; z < m.nz; z++) if (ex[z] >= 0) r.exitLoad[ex[z]] += x[m.oN + z] / ens.length;
        for (int l = 0; l < v.nl(); l++)
            if (v.links.get(l).isExit()) r.exitTime[l] = r.exitLoad[l] / (v.links.get(l).width() * Diagram.sfpeMaxFlow());
        return r;
    }
}
