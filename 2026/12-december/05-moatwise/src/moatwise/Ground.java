package moatwise;

/** The strength and weight of the sand at any point, as the slope-stability engine sees it. */
public interface Ground {
    double surface(double x);

    double xmin();

    double xmax();

    /** Lowest depth a slip surface may reach (a firm stratum, or the bottom of the model). */
    double floor();

    double tanPhi();

    /** Unit weight (N/m^3). */
    double gamma(double x, double y);

    /** Apparent cohesion (Pa). */
    double cohesion(double x, double y);

    /** Positive pore-water pressure (Pa), zero above the water table. */
    double pore(double x, double y);

    /** Depth of open water standing on the surface at x (a flooded moat); its weight bears on the slices. */
    default double pond(double x) { return 0; }

    /** True when gamma does not vary, so a column's weight is exact without sampling. */
    default boolean uniform() { return false; }

    /** Homogeneous ground: used for textbook checks and for the water-mix table. */
    record Uniform(Profile profile, double gammaValue, double c, double phiTan, double floorY) implements Ground {
        public double surface(double x) { return profile.surface(x); }
        public double xmin() { return profile.xmin(); }
        public double xmax() { return profile.xmax(); }
        public double floor() { return floorY; }
        public double tanPhi() { return phiTan; }
        public double gamma(double x, double y) { return gammaValue; }
        public double cohesion(double x, double y) { return c; }
        public double pore(double x, double y) { return 0; }
        @Override public boolean uniform() { return true; }
    }

    /** Ground whose strength comes from a moisture field and a water table. */
    record Moist(Moisture field, Soil soil, double waterLevel) implements Ground {
        public double surface(double x) { return field.profile.surface(x); }
        public double xmin() { return field.profile.xmin(); }
        public double xmax() { return field.profile.xmax(); }
        public double floor() { return field.y0; }
        public double tanPhi() { return soil.tanPhi; }
        public double gamma(double x, double y) { return soil.unitWeight(field.thetaAt(x, y)); }
        public double cohesion(double x, double y) {
            return y < waterLevel ? 0.0 : soil.cohesion(field.thetaAt(x, y));
        }
        public double pore(double x, double y) { return Math.max(0, waterLevel - y) * Soil.GAMMA_W; }
        @Override public double pond(double x) { return Math.max(0, waterLevel - surface(x)); }
    }
}
