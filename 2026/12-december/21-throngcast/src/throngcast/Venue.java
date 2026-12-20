package throngcast;

import java.io.IOException;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Set;
import java.util.regex.Pattern;

/**
 * A venue as a network: zones (areas where people stand), entrances (gates with a queue outside),
 * links (doorways and passages between zones) and exits, plus the sensors that report on them.
 * Parsed from a small line-based text format and validated before anything else runs.
 */
public final class Venue {
    /** Hard caps that keep every later computation bounded. */
    static final int MAX_ZONES = 64, MAX_LINKS = 256, MAX_ENTRANCES = 32, MAX_SENSORS = 64, MAX_PROFILE = 200;
    static final int MAX_LINES = 5000, MAX_LINE = 1000;
    static final long MAX_BYTES = 1L << 20;
    private static final Pattern ID = Pattern.compile("[A-Za-z][A-Za-z0-9_-]{0,31}");

    /** A standing area. Area in m², expected occupancy at the start, mean dwell time in seconds. */
    public record Zone(String id, String label, double area, double start, double dwell) { }

    /** A doorway or passage from zone {@code from} to zone {@code to}; {@code to == -1} is an exit. */
    public record Link(String id, int from, int to, double width, double length, double share) {
        boolean isExit() { return to < 0; }
    }

    /** A gate from outside into zone {@code to}, its peak admission rate (people/s) and arrival profile. */
    public record Entrance(String id, int to, double capacity, double queue, double[] times, double[] rates) {
        /** Expected arrival rate (people/s) at time t, piecewise linear, flat outside the profile. */
        double rate(double t) {
            if (times.length == 0) return 0;
            if (t <= times[0]) return rates[0];
            for (int i = 1; i < times.length; i++) {
                if (t <= times[i]) {
                    double w = (t - times[i - 1]) / (times[i] - times[i - 1]);
                    return rates[i - 1] + w * (rates[i] - rates[i - 1]);
                }
            }
            return rates[rates.length - 1];
        }
    }

    /** Sensor kinds: a count line on a flow (people crossing per report) or a camera estimate of a zone's occupancy. */
    public enum Kind { COUNTER, CAMERA }

    /**
     * A sensor. For a counter, {@code target} indexes the flow list (entrances first, then links);
     * for a camera it indexes the zones. {@code sd} is the relative measurement error.
     */
    public record Sensor(String id, Kind kind, int target, double sd) { }

    String name = "Unnamed venue";
    double step = 10;
    double limit = 4.0;
    double arrivalSd = 0.3, dwellSd = 0.4, startSd = 0.25, shareConc = 40;
    final List<Zone> zones = new ArrayList<>();
    final List<Link> links = new ArrayList<>();
    final List<Entrance> entrances = new ArrayList<>();
    final List<Sensor> sensors = new ArrayList<>();

    int nz() { return zones.size(); }
    int nl() { return links.size(); }
    int ng() { return entrances.size(); }
    /** Number of flows a counter can sit on: entrances, then links (including exits). */
    int nflows() { return entrances.size() + links.size(); }

    String flowName(int f) { return f < ng() ? entrances.get(f).id() : links.get(f - ng()).id(); }

    int zoneIndex(String id) {
        for (int i = 0; i < zones.size(); i++) if (zones.get(i).id().equals(id)) return i;
        return -1;
    }

    int flowIndex(String id) {
        for (int i = 0; i < entrances.size(); i++) if (entrances.get(i).id().equals(id)) return i;
        for (int i = 0; i < links.size(); i++) if (links.get(i).id().equals(id)) return ng() + i;
        return -1;
    }

    /** Route shares out of each zone, normalised; zero rows mean nobody leaves that zone by choice. */
    double[] normalisedShares() {
        double[] tot = new double[nz()];
        for (Link l : links) tot[l.from()] += l.share();
        double[] s = new double[nl()];
        for (int i = 0; i < nl(); i++) {
            Link l = links.get(i);
            s[i] = tot[l.from()] > 0 ? l.share() / tot[l.from()] : 0;
        }
        return s;
    }

    // ------------------------------------------------------------------ parsing

    /** Reads and validates a venue file (regular file, size-capped). */
    public static Venue load(Path p) throws IOException {
        return parse(SafeFiles.readText(p, MAX_BYTES));
    }

    /** Parses venue text; every problem is reported with its line number. */
    public static Venue parse(String text) {
        Venue v = new Venue();
        String[] lines = text.split("\r?\n", -1);
        if (lines.length > MAX_LINES) throw new IllegalArgumentException("venue file has more than " + MAX_LINES + " lines");
        Set<String> ids = new HashSet<>();
        Map<String, String[]> pendingArrive = new HashMap<>();
        List<String[]> pendingLinks = new ArrayList<>();
        List<String[]> pendingEntrances = new ArrayList<>();
        List<String[]> pendingSensors = new ArrayList<>();
        Map<String[], Integer> lineOf = new HashMap<>();
        for (int n = 0; n < lines.length; n++) {
            String raw = lines[n];
            if (raw.length() > MAX_LINE) throw new IllegalArgumentException("line " + (n + 1) + ": longer than " + MAX_LINE + " characters");
            int hash = raw.indexOf('#');
            String line = (hash >= 0 && !insideQuotes(raw, hash) ? raw.substring(0, hash) : raw).strip();
            if (line.isEmpty()) continue;
            String[] tok;
            try { tok = tokenize(line); }
            catch (IllegalArgumentException e) { throw new IllegalArgumentException("line " + (n + 1) + ": " + e.getMessage()); }
            lineOf.put(tok, n + 1);
            try {
                switch (tok[0].toLowerCase(Locale.ROOT)) {
                    case "venue" -> { need(tok, 2); v.name = cleanLabel(tok[1]); }
                    case "step" -> { need(tok, 2); v.step = num(tok[1], "step", 2, 60); }
                    case "limit" -> { need(tok, 2); v.limit = num(tok[1], "limit", 1.0, Diagram.KMAX - 0.4); }
                    case "uncertainty" -> {
                        Map<String, String> kv = keyValues(tok, 1, Set.of("arrival", "dwell", "start", "shares"));
                        if (kv.containsKey("arrival")) v.arrivalSd = num(kv.get("arrival"), "arrival", 0, 2);
                        if (kv.containsKey("dwell")) v.dwellSd = num(kv.get("dwell"), "dwell", 0, 2);
                        if (kv.containsKey("start")) v.startSd = num(kv.get("start"), "start", 0, 2);
                        if (kv.containsKey("shares")) v.shareConc = num(kv.get("shares"), "shares", 2, 1e6);
                    }
                    case "zone" -> {
                        need(tok, 2);
                        String id = newId(tok[1], ids);
                        Map<String, String> kv = keyValues(tok, 2, Set.of("area", "start", "dwell", "label"));
                        double area = num(req(kv, "area"), "area", 10, 1e6);
                        double start = num(kv.getOrDefault("start", "0"), "start", 0, Diagram.KMAX * area);
                        double dwell = num(kv.getOrDefault("dwell", "600"), "dwell", 10, 86400);
                        if (v.zones.size() >= MAX_ZONES) throw new IllegalArgumentException("more than " + MAX_ZONES + " zones");
                        v.zones.add(new Zone(id, cleanLabel(kv.getOrDefault("label", id)), area, start, dwell));
                    }
                    case "entrance" -> { need(tok, 2); newId(tok[1], ids); pendingEntrances.add(tok); }
                    case "link", "exit" -> { need(tok, 2); newId(tok[1], ids); pendingLinks.add(tok); }
                    case "counter", "camera" -> { need(tok, 2); newId(tok[1], ids); pendingSensors.add(tok); }
                    case "arrive" -> {
                        need(tok, 3);
                        if (pendingArrive.put(tok[1], tok) != null) throw new IllegalArgumentException("second arrive line for " + tok[1]);
                    }
                    default -> throw new IllegalArgumentException("unknown directive '" + shorten(tok[0]) + "'");
                }
            } catch (IllegalArgumentException e) {
                throw new IllegalArgumentException("line " + (n + 1) + ": " + e.getMessage());
            }
        }
        if (v.zones.isEmpty()) throw new IllegalArgumentException("venue has no zones");
        for (String[] tok : pendingEntrances) {
            try {
                Map<String, String> kv = keyValues(tok, 2, Set.of("to", "capacity", "queue"));
                int to = zoneRef(v, req(kv, "to"));
                double cap = num(req(kv, "capacity"), "capacity", 0.01, 100);
                double q = num(kv.getOrDefault("queue", "0"), "queue", 0, 1e6);
                String[] arr = pendingArrive.remove(tok[1]);
                double[] times = {0}, rates = {0};
                if (arr != null) {
                    int k = arr.length - 2;
                    if (k > MAX_PROFILE) throw new IllegalArgumentException("arrival profile longer than " + MAX_PROFILE + " points");
                    times = new double[k]; rates = new double[k];
                    for (int i = 0; i < k; i++) {
                        String[] tr = arr[i + 2].split(":", -1);
                        if (tr.length != 2) throw new IllegalArgumentException("arrival point '" + shorten(arr[i + 2]) + "' is not time:rate");
                        times[i] = num(tr[0], "arrival time", 0, 86400);
                        rates[i] = num(tr[1], "arrival rate", 0, 100);
                        if (i > 0 && times[i] <= times[i - 1]) throw new IllegalArgumentException("arrival times must increase");
                    }
                }
                if (v.entrances.size() >= MAX_ENTRANCES) throw new IllegalArgumentException("more than " + MAX_ENTRANCES + " entrances");
                v.entrances.add(new Entrance(tok[1], to, cap, q, times, rates));
            } catch (IllegalArgumentException e) {
                throw new IllegalArgumentException("line " + lineOf.get(tok) + ": " + e.getMessage());
            }
        }
        if (!pendingArrive.isEmpty()) throw new IllegalArgumentException("arrive line for unknown entrance '" + shorten(pendingArrive.keySet().iterator().next()) + "'");
        for (String[] tok : pendingLinks) {
            try {
                boolean exit = tok[0].equalsIgnoreCase("exit");
                Map<String, String> kv = keyValues(tok, 2, exit ? Set.of("from", "width", "length", "share") : Set.of("from", "to", "width", "length", "share"));
                int from = zoneRef(v, req(kv, "from"));
                int to = exit ? -1 : zoneRef(v, req(kv, "to"));
                if (to == from) throw new IllegalArgumentException("link from a zone to itself");
                double w = num(req(kv, "width"), "width", 0.5, 100);
                double len = num(kv.getOrDefault("length", "30"), "length", 1, 5000);
                double share = num(kv.getOrDefault("share", "1"), "share", 0, 1000);
                if (v.links.size() >= MAX_LINKS) throw new IllegalArgumentException("more than " + MAX_LINKS + " links");
                v.links.add(new Link(tok[1], from, to, w, len, share));
            } catch (IllegalArgumentException e) {
                throw new IllegalArgumentException("line " + lineOf.get(tok) + ": " + e.getMessage());
            }
        }
        for (String[] tok : pendingSensors) {
            try {
                boolean cam = tok[0].equalsIgnoreCase("camera");
                Map<String, String> kv = keyValues(tok, 2, cam ? Set.of("zone", "sd") : Set.of("on", "sd"));
                double sd = num(kv.getOrDefault("sd", cam ? "0.15" : "0.05"), "sd", 0.001, 1);
                int target;
                if (cam) target = zoneRef(v, req(kv, "zone"));
                else {
                    target = v.flowIndex(req(kv, "on"));
                    if (target < 0) throw new IllegalArgumentException("counter on unknown entrance, link or exit '" + shorten(kv.get("on")) + "'");
                }
                for (Sensor o : v.sensors)
                    if (o.kind() == (cam ? Kind.CAMERA : Kind.COUNTER) && o.target() == target)
                        throw new IllegalArgumentException("sensor " + o.id() + " already covers that " + (cam ? "zone" : "flow"));
                if (v.sensors.size() >= MAX_SENSORS) throw new IllegalArgumentException("more than " + MAX_SENSORS + " sensors");
                v.sensors.add(new Sensor(tok[1], cam ? Kind.CAMERA : Kind.COUNTER, target, sd));
            } catch (IllegalArgumentException e) {
                throw new IllegalArgumentException("line " + lineOf.get(tok) + ": " + e.getMessage());
            }
        }
        return v;
    }

    /** Problems that are legal but worth a warning (and that egress planning needs). */
    List<String> warnings() {
        List<String> w = new ArrayList<>();
        if (entrances.isEmpty()) w.add("no entrances: nobody arrives during the event");
        if (links.stream().noneMatch(Link::isExit)) w.add("no exits: nobody can leave and egress cannot be planned");
        int[] dist = Egress.hopsToExit(this);
        for (int i = 0; i < nz(); i++) {
            if (dist[i] < 0) w.add("zone " + zones.get(i).id() + " has no route to any exit");
            double s = 0;
            for (Link l : links) if (l.from() == i) s += l.share();
            if (s == 0) w.add("zone " + zones.get(i).id() + " has no outgoing route share: people there never move on");
            if (zones.get(i).start() / zones.get(i).area() > limit) w.add("zone " + zones.get(i).id() + " already starts above the density limit");
        }
        if (sensors.isEmpty()) w.add("no sensors: assimilation will just be the prior forecast");
        return w;
    }

    // ------------------------------------------------------------------ helpers

    static boolean insideQuotes(String s, int pos) {
        boolean in = false;
        for (int i = 0; i < pos; i++) if (s.charAt(i) == '"') in = !in;
        return in;
    }

    /** Splits on whitespace, keeping "quoted strings" (which may follow key=) together. */
    static String[] tokenize(String line) {
        List<String> out = new ArrayList<>();
        StringBuilder cur = new StringBuilder();
        boolean in = false, any = false;
        for (int i = 0; i < line.length(); i++) {
            char c = line.charAt(i);
            if (c == '"') { in = !in; any = true; continue; }
            if (!in && Character.isWhitespace(c)) {
                if (any) { out.add(cur.toString()); cur.setLength(0); any = false; }
                continue;
            }
            if (Character.isISOControl(c)) throw new IllegalArgumentException("control character in line");
            cur.append(c); any = true;
        }
        if (in) throw new IllegalArgumentException("unclosed quote");
        if (any) out.add(cur.toString());
        if (out.size() > 300) throw new IllegalArgumentException("too many fields on one line");
        return out.toArray(new String[0]);
    }

    static void need(String[] tok, int n) {
        if (tok.length < n) throw new IllegalArgumentException(tok[0] + " needs at least " + (n - 1) + " value(s)");
        if (n == 2 && tok.length > 2 && !tok[0].matches("(?i)zone|entrance|link|exit|counter|camera|arrive"))
            throw new IllegalArgumentException(tok[0] + " takes one value");
    }

    static String newId(String id, Set<String> ids) {
        if (!ID.matcher(id).matches()) throw new IllegalArgumentException("bad name '" + shorten(id) + "' (letter, then up to 31 letters, digits, _ or -)");
        if (!ids.add(id)) throw new IllegalArgumentException("name '" + id + "' used twice");
        return id;
    }

    static Map<String, String> keyValues(String[] tok, int from, Set<String> allowed) {
        Map<String, String> kv = new HashMap<>();
        for (int i = from; i < tok.length; i++) {
            int eq = tok[i].indexOf('=');
            if (eq <= 0) throw new IllegalArgumentException("expected key=value, got '" + shorten(tok[i]) + "'");
            String k = tok[i].substring(0, eq).toLowerCase(Locale.ROOT);
            if (!allowed.contains(k)) throw new IllegalArgumentException("unknown key '" + shorten(k) + "'");
            if (kv.put(k, tok[i].substring(eq + 1)) != null) throw new IllegalArgumentException("key '" + k + "' given twice");
        }
        return kv;
    }

    static String req(Map<String, String> kv, String k) {
        String s = kv.get(k);
        if (s == null) throw new IllegalArgumentException("missing " + k + "=");
        return s;
    }

    static int zoneRef(Venue v, String id) {
        int z = v.zoneIndex(id);
        if (z < 0) throw new IllegalArgumentException("unknown zone '" + shorten(id) + "'");
        return z;
    }

    /** Parses a finite number within [lo, hi]; refuses NaN, infinities, hex and oversized strings. */
    static double num(String s, String what, double lo, double hi) {
        if (s == null || s.isEmpty() || s.length() > 32 || !s.matches("[+-]?[0-9]*\\.?[0-9]+([eE][+-]?[0-9]{1,3})?"))
            throw new IllegalArgumentException(what + " '" + shorten(s) + "' is not a number");
        double d = Double.parseDouble(s);
        if (!Double.isFinite(d) || d < lo || d > hi)
            throw new IllegalArgumentException(String.format(Locale.ROOT, "%s %s is outside %g..%g", what, shorten(s), lo, hi));
        return d;
    }

    static String cleanLabel(String s) {
        StringBuilder b = new StringBuilder();
        for (int i = 0; i < s.length() && b.length() < 60; i++) {
            char c = s.charAt(i);
            if (!Character.isISOControl(c)) b.append(c);
        }
        String r = b.toString().strip();
        return r.isEmpty() ? "-" : r;
    }

    static String shorten(String s) {
        if (s == null) return "";
        String t = s.length() > 24 ? s.substring(0, 24) + "..." : s;
        return t.replaceAll("\\p{Cntrl}", "?");
    }
}
