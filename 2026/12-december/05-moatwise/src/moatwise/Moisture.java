package moatwise;

import java.util.function.DoubleUnaryOperator;

/**
 * Water moving through the castle and the beach under it: Richards' equation in mixed form,
 *
 * <pre>  d theta(h)/dt = div( K(h) grad(h + y) ) - evaporation</pre>
 *
 * solved on a square grid by backward Euler with the modified Picard iteration of Celia, Bouloutas
 * and Zarba (1990). Working in pressure head h keeps a still water table exactly still (the flux
 * K (dh/dy + 1) vanishes on a hydrostatic profile) and stays well-posed in saturated sand, while
 * updating theta(h) rather than h conserves mass. Each Picard step is a symmetric positive-definite
 * system, solved by conjugate gradients with an incomplete-Cholesky preconditioner.
 *
 * <p>Cells below the water table, and the bottom row, are held at hydrostatic pressure from the
 * table, so the capillary fringe rises and falls with the tide. Evaporation leaves through faces
 * open to the air, explicitly, and slows once the surface sand dries (stage-two drying).
 */
public final class Moisture {
    static final int MAX_CELLS = 60_000;
    static final int MAX_PICARD = 30;
    static final double PICARD_TOL = 1e-6; // metres of head
    static final double CG_TOL = 1e-10;
    static final double SE_EVAP = 0.3;
    /** Wall-clock limit for a whole command (set by Main; 0 = none); every solver step checks it. */
    static volatile long deadlineNanos;

    final Profile profile;
    final Hydraulics hyd;
    final double h;
    final int nx;
    final int ny;
    final double x0;
    final double y0;
    final boolean[] soil;
    final double[] theta;
    final double[] head;
    final boolean[] fixed;
    final DoubleUnaryOperator waterLevel; // metres, as a function of seconds; null = sealed bottom
    final double evapTop;
    final double evapSide;
    final boolean gravity;

    double time;
    double evaporated;   // cell-units of theta (multiply by h^2 for m^3 per metre)
    double exchanged;    // net water given by the held cells (table and bottom): the rest of the books
    int cgIterations;
    int picardIterations;
    int steps;

    private final Table table;
    private final int[] free;
    private final int[] index;
    private double[] off;
    private int[] nb;

    /**
     * @param cell grid spacing (m)
     * @param depth beach depth modelled under the castle (m)
     * @param initial water content of the castle sand above the beach
     * @param level water-table height (m) as a function of time (s), or null for a sealed bottom
     */
    public Moisture(Profile profile, Hydraulics hyd, double cell, double depth, double initial,
                    DoubleUnaryOperator level, double evapTopMps, double evapSideMps, boolean gravity) {
        if (!(cell >= 0.002 && cell <= 0.1)) throw new IllegalArgumentException("cell size must be 2 mm to 10 cm");
        if (!(depth >= cell && depth <= 2)) throw new IllegalArgumentException("depth out of range");
        if (profile.lowest() < -depth + 2 * cell) throw new IllegalArgumentException("the moat is deeper than the modelled beach: raise depth_m");
        if (!(evapTopMps >= 0 && evapSideMps >= 0 && evapTopMps < 1e-5 && evapSideMps < 1e-5)) {
            throw new IllegalArgumentException("evaporation rate out of range");
        }
        if (!Double.isFinite(initial)) throw new IllegalArgumentException("initial water is not a number");
        this.profile = profile;
        this.hyd = hyd;
        this.table = new Table(hyd);
        this.h = cell;
        this.x0 = profile.xmin();
        this.y0 = -depth;
        this.nx = (int) Math.ceil((profile.xmax() - profile.xmin()) / cell - 1e-9);
        this.ny = (int) Math.ceil((profile.top() + depth) / cell - 1e-9);
        if ((long) nx * ny > MAX_CELLS) throw new IllegalArgumentException("grid too large: use a bigger cell size");
        this.waterLevel = level;
        this.evapTop = evapTopMps;
        this.evapSide = evapSideMps;
        this.gravity = gravity;
        int cells = nx * ny;
        soil = new boolean[cells];
        theta = new double[cells];
        head = new double[cells];
        fixed = new boolean[cells];
        index = new int[cells];
        int count = 0;
        for (int j = 0; j < ny; j++) {
            for (int i = 0; i < nx; i++) {
                int k = id(i, j);
                soil[k] = yc(j) < profile.surface(xc(i));
                if (soil[k]) count++;
            }
        }
        free = new int[count];
        double lvl0 = level == null ? Double.NaN : level.applyAsDouble(0);
        for (int j = 0; j < ny; j++) {
            for (int i = 0; i < nx; i++) {
                int k = id(i, j);
                if (!soil[k]) continue;
                double yc = yc(j);
                if (yc >= 0 || level == null) setTheta(k, clampTheta(initial));
                else setHead(k, lvl0 - yc); // the beach starts in equilibrium with the table
            }
        }
        applyHeld();
    }

    int id(int i, int j) { return j * nx + i; }
    double xc(int i) { return x0 + (i + 0.5) * h; }
    double yc(int j) { return y0 + (j + 0.5) * h; }

    double clampTheta(double t) { return Math.max(hyd.residual(), Math.min(hyd.saturated(), t)); }

    /** Sets a cell's water content and the matching head. */
    void setTheta(int k, double t) {
        theta[k] = t;
        head[k] = hyd.head(t);
    }

    void setHead(int k, double hd) {
        head[k] = Math.max(-Soil.MAX_SUCTION, hd);
        theta[k] = hyd.theta(head[k]);
    }

    private void applyHeld() {
        if (waterLevel == null) return;
        double lvl = waterLevel.applyAsDouble(time);
        for (int j = 0; j < ny; j++) {
            for (int i = 0; i < nx; i++) {
                int k = id(i, j);
                if (!soil[k]) continue;
                double yc = yc(j);
                boolean held = yc < lvl || j == 0;
                if (held) setHead(k, lvl - yc);
                else if (fixed[k] && head[k] > 0) setHead(k, 0); // newly freed: saturated, not pressurised
                fixed[k] = held;
            }
        }
    }

    public double totalWater() {
        double s = 0;
        for (int k = 0; k < theta.length; k++) if (soil[k]) s += theta[k];
        return s;
    }

    /** Mean effective saturation of the castle (the sand above the beach). */
    public double castleSaturation() {
        double s = 0;
        int c = 0;
        double span = hyd.saturated() - hyd.residual();
        for (int j = 0; j < ny; j++) {
            if (yc(j) < 0) continue;
            for (int i = 0; i < nx; i++) {
                int k = id(i, j);
                if (soil[k]) { s += (theta[k] - hyd.residual()) / span; c++; }
            }
        }
        return c == 0 ? 0 : s / c;
    }

    /** Water content at a point, interpolated between soil cell centres. */
    public double thetaAt(double x, double y) {
        double fx = (x - x0) / h - 0.5;
        double fy = (y - y0) / h - 0.5;
        int i0 = (int) Math.floor(fx);
        int j0 = (int) Math.floor(fy);
        double tx = fx - i0;
        double ty = fy - j0;
        double sum = 0;
        double wsum = 0;
        for (int dj = 0; dj <= 1; dj++) {
            for (int di = 0; di <= 1; di++) {
                int i = Math.max(0, Math.min(nx - 1, i0 + di));
                int j = Math.max(0, Math.min(ny - 1, j0 + dj));
                int k = id(i, j);
                if (!soil[k]) continue;
                double w = (di == 0 ? 1 - tx : tx) * (dj == 0 ? 1 - ty : ty) + 1e-9;
                sum += w * theta[k];
                wsum += w;
            }
        }
        if (wsum > 0) return sum / wsum;
        int i = Math.max(0, Math.min(nx - 1, (int) Math.floor((x - x0) / h)));
        for (int j = Math.max(0, Math.min(ny - 1, (int) Math.floor((y - y0) / h))); j >= 0; j--) {
            if (soil[id(i, j)]) return theta[id(i, j)];
        }
        return hyd.residual();
    }

    private boolean isSoil(int i, int j) {
        return i >= 0 && i < nx && j >= 0 && j < ny && soil[id(i, j)];
    }

    /** Advance by dt seconds. */
    public void step(double dt) {
        if (!(dt > 0 && dt <= 3600)) throw new IllegalArgumentException("time step out of range");
        if (deadlineNanos != 0 && System.nanoTime() - deadlineNanos > 0) throw new IllegalStateException("time limit reached");
        double thr = hyd.residual();
        double span = hyd.saturated() - thr;
        double totalBefore = totalWater();
        double[] src = new double[theta.length];
        double rate = dt / h;
        double evapNow = 0;
        // Explicit evaporation from faces open to the air.
        for (int j = 0; j < ny; j++) {
            for (int i = 0; i < nx; i++) {
                int k = id(i, j);
                if (!soil[k] || fixed[k]) continue;
                int sides = (isSoil(i - 1, j) || i == 0 ? 0 : 1) + (isSoil(i + 1, j) || i == nx - 1 ? 0 : 1);
                int tops = isSoil(i, j + 1) ? 0 : 1;
                if (sides + tops == 0) continue;
                double se = (theta[k] - thr) / span;
                double f = Math.min(1.0, Math.max(0.0, se / SE_EVAP));
                double loss = Math.min((tops * evapTop + sides * evapSide) * f * rate, Math.max(0, 0.5 * (theta[k] - thr)));
                src[k] -= loss;
                evapNow += loss;
            }
        }
        int nf = 0;
        for (int k = 0; k < theta.length; k++) {
            if (soil[k] && !fixed[k]) { index[k] = nf; free[nf++] = k; } else index[k] = -1;
        }
        if (off == null || off.length < 4 * nf) { off = new double[4 * nf]; nb = new int[4 * nf]; }
        double[] old = theta.clone();
        double[] hm = head.clone();
        double[] kc = new double[theta.length];
        double[] cc = new double[theta.length];
        double[] tc = new double[theta.length];
        double[] x = new double[nf];
        double[] diag = new double[nf];
        double[] rhs = new double[nf];
        double c = dt / (h * h);
        final int[][] dirs = {{-1, 0}, {1, 0}, {0, -1}, {0, 1}};
        for (int it = 0; it < MAX_PICARD; it++) {
            picardIterations++;
            for (int k = 0; k < theta.length; k++) {
                if (!soil[k]) continue;
                if (hm[k] >= 0) {
                    kc[k] = hyd.conductivityAtHead(hm[k]);
                    cc[k] = hyd.capacity(hm[k]);
                    tc[k] = hyd.theta(hm[k]);
                } else {
                    double u = table.position(hm[k]);
                    kc[k] = table.at(table.kk, u);
                    cc[k] = table.at(table.cp, u);
                    tc[k] = table.at(table.th, u);
                }
            }
            for (int a = 0; a < nf; a++) {
                int k = free[a];
                int i = k % nx;
                int j = k / nx;
                double cap = cc[k];
                double d = cap + 1e-12;
                double r = cap * hm[k] - (tc[k] - old[k]) + src[k];
                for (int s = 0; s < 4; s++) {
                    nb[4 * a + s] = -1;
                    off[4 * a + s] = 0;
                    int ii = i + dirs[s][0];
                    int jj = j + dirs[s][1];
                    if (!isSoil(ii, jj)) continue;
                    int q = id(ii, jj);
                    double kf = 0.5 * (kc[k] + kc[q]);
                    double w = c * kf;
                    d += w;
                    if (gravity && s == 3) r += rate * kf;   // water from above, pulled down
                    if (gravity && s == 2) r -= rate * kf;   // water to below
                    if (fixed[q]) r += w * hm[q];
                    else { nb[4 * a + s] = index[q]; off[4 * a + s] = w; }
                }
                diag[a] = d;
                rhs[a] = r;
                x[a] = hm[k];
            }
            cgIterations += conjugateGradient(diag, off, nb, rhs, x, nf);
            double change = 0;
            for (int a = 0; a < nf; a++) {
                int k = free[a];
                double nh = Math.max(-Soil.MAX_SUCTION, Math.min(10.0, x[a]));
                // Converged when the head settles, measured as water content where the sand is very dry.
                double dm = hm[k] > -5 ? Math.abs(nh - hm[k]) : 1e3 * Math.abs(table.theta(nh) - table.theta(hm[k]));
                change = Math.max(change, dm);
                hm[k] = nh;
            }
            if (change < PICARD_TOL) break;
        }
        for (int a = 0; a < nf; a++) {
            int k = free[a];
            head[k] = hm[k];
            theta[k] = table.theta(hm[k]);
        }
        evaporated += evapNow;
        time += dt;
        steps++;
        applyHeld();
        exchanged += totalWater() - totalBefore + evapNow;
    }

    /**
     * Solves the symmetric positive-definite system (diag - off) x = rhs in place by conjugate
     * gradients with an incomplete-Cholesky IC(0) preconditioner (exact fill pattern of the
     * five-point stencil, Meijerink and van der Vorst 1977); returns the iterations used.
     */
    static int conjugateGradient(double[] diag, double[] off, int[] nb, double[] rhs, double[] x, int n) {
        double[] piv = new double[n];
        for (int a = 0; a < n; a++) {
            double d = diag[a];
            for (int t = 0; t < 4; t++) {
                int q = nb[4 * a + t];
                if (q >= 0 && q < a) d -= off[4 * a + t] * off[4 * a + t] / piv[q];
            }
            piv[a] = d > 1e-14 * diag[a] ? d : diag[a];
        }
        double[] r = new double[n];
        double[] z = new double[n];
        double[] p = new double[n];
        double[] ap = new double[n];
        double bnorm = 0;
        for (int a = 0; a < n; a++) {
            r[a] = rhs[a] - apply(diag, off, nb, x, a);
            bnorm += rhs[a] * rhs[a];
        }
        bnorm = Math.sqrt(bnorm);
        if (bnorm == 0) bnorm = 1;
        precondition(piv, off, nb, r, z, n);
        double rz = 0;
        for (int a = 0; a < n; a++) { p[a] = z[a]; rz += r[a] * z[a]; }
        int it;
        for (it = 0; it < 4000; it++) {
            double rn = 0;
            for (int a = 0; a < n; a++) rn += r[a] * r[a];
            if (Math.sqrt(rn) <= CG_TOL * bnorm) break;
            double pap = 0;
            for (int a = 0; a < n; a++) { ap[a] = apply(diag, off, nb, p, a); pap += p[a] * ap[a]; }
            if (pap <= 0) break;
            double alpha = rz / pap;
            for (int a = 0; a < n; a++) { x[a] += alpha * p[a]; r[a] -= alpha * ap[a]; }
            precondition(piv, off, nb, r, z, n);
            double rz2 = 0;
            for (int a = 0; a < n; a++) rz2 += r[a] * z[a];
            double beta = rz2 / rz;
            rz = rz2;
            for (int a = 0; a < n; a++) p[a] = z[a] + beta * p[a];
        }
        return it;
    }

    /** z = M^-1 r with M = (P - L) P^-1 (P - L^T): a forward then a backward triangular sweep. */
    private static void precondition(double[] piv, double[] off, int[] nb, double[] r, double[] z, int n) {
        for (int a = 0; a < n; a++) {
            double s = r[a];
            for (int t = 0; t < 4; t++) {
                int q = nb[4 * a + t];
                if (q >= 0 && q < a) s += off[4 * a + t] * z[q];
            }
            z[a] = s / piv[a];
        }
        for (int a = n - 1; a >= 0; a--) {
            double s = 0;
            for (int t = 0; t < 4; t++) {
                int q = nb[4 * a + t];
                if (q > a) s += off[4 * a + t] * z[q];
            }
            z[a] += s / piv[a];
        }
    }

    private static double apply(double[] diag, double[] off, int[] nb, double[] v, int a) {
        double s = diag[a] * v[a];
        for (int t = 0; t < 4; t++) if (nb[4 * a + t] >= 0) s -= off[4 * a + t] * v[nb[4 * a + t]];
        return s;
    }

    /**
     * theta(h), C(h) and K(h) tabulated once against log-suction and interpolated linearly: the
     * van Genuchten curves cost several pow() calls each, and the solver asks for them millions of
     * times. Heads at or above zero (saturated) go straight to the material.
     */
    static final class Table {
        static final int N = 8192;
        static final double H0 = 1e-4;
        final Hydraulics hyd;
        final double du;
        final double[] th = new double[N + 1];
        final double[] cp = new double[N + 1];
        final double[] kk = new double[N + 1];

        Table(Hydraulics hyd) {
            this.hyd = hyd;
            du = Math.log1p(Soil.MAX_SUCTION / H0) / N;
            for (int i = 0; i <= N; i++) {
                double hd = -H0 * Math.expm1(i * du);
                th[i] = hyd.theta(hd);
                cp[i] = hyd.capacity(hd);
                kk[i] = hyd.conductivityAtHead(hd);
            }
        }

        /** Fractional table position of a (negative) head. */
        double position(double hd) { return Math.log1p(-hd / H0) / du; }

        double at(double[] v, double u) {
            if (u >= N) return v[N];
            int i = (int) u;
            double w = u - i;
            return v[i] + w * (v[i + 1] - v[i]);
        }

        double theta(double hd) { return hd >= 0 ? hyd.theta(hd) : at(th, position(hd)); }
    }
}
