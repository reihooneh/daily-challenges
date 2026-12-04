package moatwise;

import java.io.IOException;
import java.io.InputStream;
import java.nio.ByteBuffer;
import java.nio.charset.CharacterCodingException;
import java.nio.charset.CodingErrorAction;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.LinkOption;
import java.nio.file.Path;
import java.nio.file.attribute.BasicFileAttributes;
import java.util.HashMap;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.Set;

/**
 * A castle description: the sand, the water mixed in, the weather, the tide and the shape.
 * Parsed from a small "key = value" file with a strict whitelist of keys and bounds on every number.
 */
public final class Config {
    static final int MAX_BYTES = 16 * 1024;
    static final int MAX_LINES = 200;
    static final int MAX_LINE = 400;

    /** Name, low bound, high bound, default. */
    record Key(String name, double lo, double hi, double dflt) {}

    static final Map<String, Key> KEYS = new LinkedHashMap<>();
    static {
        key("phi_deg", 20, 50, 35);
        key("porosity", 0.25, 0.55, 0.40);
        key("theta_r", 0.0, 0.15, 0.03);
        key("vg_alpha", 0.5, 40, 3.5);
        key("vg_n", 1.5, 15, 6.0);
        key("ks", 1e-7, 1e-3, 6e-5);
        key("grain_density", 2000, 3500, 2650);
        key("water", 0.01, 0.55, 0.12);
        key("evap_mm_per_h", 0, 5, 0.35);
        key("side_evap_ratio", 0, 1, 0.5);
        key("tide_mean_m", -2, 0, -0.35);
        key("tide_amp_m", 0, 2, 0.12);
        key("tide_high_h", -12, 24, 4.0);
        key("hours", 0.5, 48, 6);
        key("target_fs", 1.0, 3.0, 1.3);
        key("cell_m", 0.005, 0.1, 0.01);
        key("depth_m", 0.05, 1.0, 0.25);
        key("min_slip_m", 0.0, 0.2, 0.02);
        key("cov_phi", 0, 0.3, 0.06);
        key("cov_water", 0, 0.5, 0.15);
        key("cov_alpha", 0, 0.5, 0.20);
        key("cov_porosity", 0, 0.1, 0.03);
        key("cov_evap", 0, 0.8, 0.30);
    }

    private static void key(String n, double lo, double hi, double d) { KEYS.put(n, new Key(n, lo, hi, d)); }

    static final Set<String> TEXT_KEYS = Set.of("name", "profile");
    static final double TIDE_PERIOD_H = 12.42; // principal lunar semidiurnal (M2) period

    final Map<String, Double> values;
    final String name;
    final Profile profile;

    Config(Map<String, Double> values, String name, Profile profile) {
        this.values = Map.copyOf(values);
        this.name = name;
        this.profile = profile;
        if (get("theta_r") >= get("porosity") - 0.05) throw new IllegalArgumentException("theta_r must sit well below porosity");
        if (get("water") > get("porosity")) throw new IllegalArgumentException("water cannot exceed porosity");
        if (get("tide_mean_m") + get("tide_amp_m") > 0) throw new IllegalArgumentException("high tide must stay below the beach surface (overtopping is not modelled)");
        if (get("tide_mean_m") - get("tide_amp_m") < -2) throw new IllegalArgumentException("low tide too low");
        soil();
    }

    public double get(String k) {
        Double v = values.get(k);
        if (v == null) throw new IllegalArgumentException("unknown key " + k);
        return v;
    }

    public Config with(String k, double v) {
        Key key = KEYS.get(k);
        if (key == null) throw new IllegalArgumentException("unknown key " + k);
        Map<String, Double> m = new HashMap<>(values);
        if (!Double.isFinite(v)) throw new IllegalArgumentException(k + " is not a number");
        m.put(k, Math.max(key.lo(), Math.min(key.hi(), v)));
        m.put("water", Math.min(m.get("water"), m.get("porosity")));
        return new Config(m, name, profile);
    }

    public Config withProfile(Profile p) { return new Config(values, name, p); }

    public Soil soil() {
        return new Soil(get("phi_deg"), get("porosity"), get("theta_r"), get("vg_alpha"), get("vg_n"),
                get("ks"), get("grain_density"));
    }

    /** Tide height (m, relative to the beach surface) at a time in seconds. */
    public double tide(double seconds) {
        double hours = seconds / 3600.0;
        return get("tide_mean_m") + get("tide_amp_m") * Math.cos(2 * Math.PI * (hours - get("tide_high_h")) / TIDE_PERIOD_H);
    }

    /** Reads a castle file: a regular file (no symlinks), small, valid UTF-8, no control characters. */
    public static Config load(Path path) throws IOException {
        BasicFileAttributes at = Files.readAttributes(path, BasicFileAttributes.class, LinkOption.NOFOLLOW_LINKS);
        if (!at.isRegularFile()) throw new IllegalArgumentException("not a regular file: " + path.getFileName());
        if (at.size() > MAX_BYTES) throw new IllegalArgumentException("castle file is larger than 16 KB");
        byte[] bytes;
        try (InputStream in = Files.newInputStream(path, LinkOption.NOFOLLOW_LINKS)) {
            bytes = in.readNBytes(MAX_BYTES + 1);
        }
        if (bytes.length > MAX_BYTES) throw new IllegalArgumentException("castle file is larger than 16 KB");
        String text;
        try {
            text = StandardCharsets.UTF_8.newDecoder()
                    .onMalformedInput(CodingErrorAction.REPORT)
                    .onUnmappableCharacter(CodingErrorAction.REPORT)
                    .decode(ByteBuffer.wrap(bytes)).toString();
        } catch (CharacterCodingException e) {
            throw new IllegalArgumentException("castle file is not valid UTF-8");
        }
        return parse(text);
    }

    public static Config parse(String text) {
        if (text.length() > MAX_BYTES) throw new IllegalArgumentException("castle text too long");
        String[] lines = text.split("\n", -1);
        if (lines.length > MAX_LINES) throw new IllegalArgumentException("too many lines");
        Map<String, Double> vals = new HashMap<>();
        for (Key k : KEYS.values()) vals.put(k.name(), k.dflt());
        String name = "castle";
        Profile profile = null;
        Set<String> seen = new java.util.HashSet<>();
        int lineNo = 0;
        for (String raw : lines) {
            lineNo++;
            String line = raw.endsWith("\r") ? raw.substring(0, raw.length() - 1) : raw;
            if (line.length() > MAX_LINE) throw new IllegalArgumentException("line " + lineNo + " is too long");
            for (int i = 0; i < line.length(); i++) {
                char ch = line.charAt(i);
                if (ch < 0x20 && ch != '\t' || ch == 0x7f || (ch >= 0x80 && ch < 0xa0)) {
                    throw new IllegalArgumentException("line " + lineNo + " has a control character");
                }
            }
            int hash = line.indexOf('#');
            if (hash >= 0) line = line.substring(0, hash);
            line = line.strip();
            if (line.isEmpty()) continue;
            int eq = line.indexOf('=');
            if (eq <= 0) throw new IllegalArgumentException("line " + lineNo + ": expected key = value");
            String k = line.substring(0, eq).strip().toLowerCase(java.util.Locale.ROOT);
            String v = line.substring(eq + 1).strip();
            if (!seen.add(k)) throw new IllegalArgumentException("line " + lineNo + ": " + k + " given twice");
            if (k.equals("name")) {
                if (!v.matches("[\\p{L}\\p{N} .,'()_-]{1,60}")) throw new IllegalArgumentException("line " + lineNo + ": name must be 1-60 plain characters");
                name = v;
            } else if (k.equals("profile")) {
                profile = parseProfile(v, lineNo);
            } else {
                Key key = KEYS.get(k);
                if (key == null) throw new IllegalArgumentException("line " + lineNo + ": unknown key '" + safe(k) + "'");
                double d = number(v, lineNo);
                if (d < key.lo() || d > key.hi()) {
                    throw new IllegalArgumentException("line " + lineNo + ": " + k + " must be between " + key.lo() + " and " + key.hi());
                }
                vals.put(k, d);
            }
        }
        if (profile == null) throw new IllegalArgumentException("the castle file needs a profile line");
        return new Config(vals, name, profile);
    }

    static Profile parseProfile(String v, int lineNo) {
        String[] pts = v.trim().split("\\s+");
        if (pts.length < 2 || pts.length > Profile.MAX_POINTS) throw new IllegalArgumentException("line " + lineNo + ": profile needs 2 to 64 points");
        double[] xs = new double[pts.length];
        double[] ys = new double[pts.length];
        for (int i = 0; i < pts.length; i++) {
            String[] xy = pts[i].split(",", -1);
            if (xy.length != 2) throw new IllegalArgumentException("line " + lineNo + ": profile points are x,y");
            xs[i] = number(xy[0], lineNo);
            ys[i] = number(xy[1], lineNo);
        }
        try {
            return new Profile(xs, ys);
        } catch (IllegalArgumentException e) {
            throw new IllegalArgumentException("line " + lineNo + ": " + e.getMessage(), e);
        }
    }

    static double number(String s, int lineNo) {
        if (!s.matches("[+-]?(\\d{1,6}(\\.\\d{0,9})?|\\.\\d{1,9})([eE][+-]?\\d{1,2})?")) {
            throw new IllegalArgumentException("line " + lineNo + ": '" + safe(s) + "' is not a plain number");
        }
        double d = Double.parseDouble(s);
        if (!Double.isFinite(d)) throw new IllegalArgumentException("line " + lineNo + ": number out of range");
        return d;
    }

    static String safe(String s) {
        String t = s.length() > 24 ? s.substring(0, 24) + "..." : s;
        return t.replaceAll("[^\\p{L}\\p{N} ._,+-]", "?");
    }
}
