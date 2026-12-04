package moatwise;

/**
 * Damp sand as an unsaturated soil.
 *
 * <p>Water retention follows van Genuchten (1980); hydraulic conductivity follows Mualem (1976);
 * the strength that water lends to sand follows the suction-stress characteristic curve of
 * Lu and Likos (2006): sigma_s = suction * Se. Dry sand and drowned sand both have no suction
 * stress, which is why only damp sand builds castles.
 */
public final class Soil implements Hydraulics {
    static final double G = 9.81;
    static final double RHO_W = 1000.0;
    static final double GAMMA_W = RHO_W * G;
    /** Effective saturation is kept inside (SE_MIN, SE_MAX): the retention curve is singular at both ends. */
    static final double SE_MIN = 1e-6;
    static final double SE_MAX = 0.995;
    /** Largest suction the moisture solver tracks (m of water): drier than this is air-dry sand. */
    static final double MAX_SUCTION = 1000;

    final double phiDeg;
    final double porosity;
    final double thetaR;
    final double alpha;
    final double n;
    final double m;
    final double ks;
    final double grainDensity;
    final double tanPhi;

    public Soil(double phiDeg, double porosity, double thetaR, double alpha, double n, double ks,
                double grainDensity) {
        if (!(phiDeg > 0 && phiDeg < 60)) throw new IllegalArgumentException("friction angle out of range");
        if (!(porosity > 0.2 && porosity < 0.6)) throw new IllegalArgumentException("porosity out of range");
        if (!(thetaR >= 0 && thetaR < porosity - 0.05)) throw new IllegalArgumentException("residual water out of range");
        if (!(alpha > 0.1 && alpha < 100)) throw new IllegalArgumentException("van Genuchten alpha out of range");
        if (!(n > 1.2 && n < 20)) throw new IllegalArgumentException("van Genuchten n out of range");
        if (!(ks > 1e-8 && ks < 1e-2)) throw new IllegalArgumentException("conductivity out of range");
        if (!(grainDensity > 1500 && grainDensity < 4000)) throw new IllegalArgumentException("grain density out of range");
        this.phiDeg = phiDeg;
        this.porosity = porosity;
        this.thetaR = thetaR;
        this.alpha = alpha;
        this.n = n;
        this.m = 1.0 - 1.0 / n;
        this.ks = ks;
        this.grainDensity = grainDensity;
        this.tanPhi = Math.tan(Math.toRadians(phiDeg));
    }

    public Soil withPhi(double p) { return new Soil(p, porosity, thetaR, alpha, n, ks, grainDensity); }
    public Soil withAlpha(double a) { return new Soil(phiDeg, porosity, thetaR, a, n, ks, grainDensity); }
    public Soil withPorosity(double p) { return new Soil(phiDeg, p, thetaR, alpha, n, ks, grainDensity); }

    public double thetaS() { return porosity; }

    /** Effective saturation, unclamped to [0,1]. */
    public double se(double theta) {
        double s = (theta - thetaR) / (porosity - thetaR);
        return Math.max(0.0, Math.min(1.0, s));
    }

    /** Capillary suction head (metres of water) at effective saturation se. */
    public double suctionHead(double se) {
        double s = Math.max(SE_MIN, Math.min(SE_MAX, se));
        return Math.pow(Math.pow(s, -1.0 / m) - 1.0, 1.0 / n) / alpha;
    }

    /** Water content in equilibrium with a suction head h (metres above the water table). */
    public double thetaAtHead(double h) {
        if (h <= 0) return porosity;
        double se = Math.pow(1.0 + Math.pow(alpha * h, n), -m);
        return thetaR + se * (porosity - thetaR);
    }

    /** Suction stress magnitude in pascals (Lu and Likos 2006): zero when dry and when saturated. */
    public double suctionStress(double theta) {
        double se = se(theta);
        if (se <= SE_MIN || se >= 1.0) return 0.0;
        return GAMMA_W * suctionHead(se) * se;
    }

    /** Apparent cohesion (Pa) that capillary bridges give: suction stress times tan(phi). */
    public double cohesion(double theta) { return suctionStress(theta) * tanPhi; }

    /** Unit weight of the mixture (N/m^3). */
    public double unitWeight(double theta) {
        return ((1.0 - porosity) * grainDensity + Math.max(0.0, theta) * RHO_W) * G;
    }

    /** Mualem-van Genuchten unsaturated conductivity (m/s). */
    public double conductivity(double theta) {
        double se = se(theta);
        if (se <= 0) return 0.0;
        if (se >= 1) return ks;
        double inner = 1.0 - Math.pow(1.0 - Math.pow(se, 1.0 / m), m);
        return ks * Math.sqrt(se) * inner * inner;
    }

    @Override
    public double theta(double h) { return h >= 0 ? porosity : thetaAtHead(-h); }

    @Override
    public double capacity(double h) {
        if (h >= 0) return 0;
        double ah = alpha * -h;
        return (porosity - thetaR) * m * n * alpha * Math.pow(ah, n - 1) * Math.pow(1.0 + Math.pow(ah, n), -m - 1);
    }

    @Override
    public double conductivityAtHead(double h) { return conductivity(theta(h)); }

    @Override
    public double head(double theta) {
        double se = se(theta);
        if (se >= 1) return 0;
        if (se <= 0) return -MAX_SUCTION;
        double s = Math.pow(Math.pow(se, -1.0 / m) - 1.0, 1.0 / n) / alpha;
        return -Math.min(MAX_SUCTION, s);
    }

    @Override
    public double residual() { return thetaR; }

    @Override
    public double saturated() { return porosity; }

    /** Water content with the most suction stress, by golden-section search (the curve is unimodal for n > 2). */
    public double bestWater() {
        double lo = thetaR + 1e-4;
        double hi = porosity - 1e-4;
        final double r = (Math.sqrt(5) - 1) / 2;
        double a = hi - r * (hi - lo);
        double b = lo + r * (hi - lo);
        double fa = suctionStress(a);
        double fb = suctionStress(b);
        for (int i = 0; i < 80 && hi - lo > 1e-7; i++) {
            if (fa > fb) { hi = b; b = a; fb = fa; a = hi - r * (hi - lo); fa = suctionStress(a); }
            else { lo = a; a = b; fa = fb; b = lo + r * (hi - lo); fb = suctionStress(b); }
        }
        return (lo + hi) / 2;
    }
}
