package throngcast;

import java.util.ArrayList;
import java.util.List;
import java.util.Random;

import static throngcast.Render.f;

/** Timings for each stage on the built-in example venue (median of several runs after a warm-up). */
final class Bench {
    private Bench() { }

    static final String VENUE = """
            venue "Bench Festival"
            step 10
            zone plaza area=1600 start=400 dwell=300
            zone front area=700 start=250 dwell=2400
            zone lawn area=2600 start=600 dwell=1800
            zone food area=900 start=200 dwell=900
            zone river area=1100 start=150 dwell=1500
            zone walk area=500 start=60 dwell=120
            entrance north to=plaza capacity=6 queue=150
            entrance south to=walk capacity=3 queue=40
            arrive north 0:1.2 1800:2.6 3600:2.2 5400:0.8
            arrive south 0:0.4 1800:0.9 3600:0.8 5400:0.3
            link plaza-lawn from=plaza to=lawn width=12 length=60 share=6
            link plaza-food from=plaza to=food width=6 length=50 share=3
            link plaza-walk from=plaza to=walk width=5 length=40 share=1
            link lawn-front from=lawn to=front width=10 length=40 share=4
            link lawn-plaza from=lawn to=plaza width=12 length=60 share=2
            link lawn-food from=lawn to=food width=6 length=50 share=2
            link front-lawn from=front to=lawn width=10 length=40 share=3
            link food-plaza from=food to=plaza width=6 length=50 share=2
            link food-lawn from=food to=lawn width=6 length=50 share=2
            link food-walk from=food to=walk width=4 length=40 share=1
            link walk-river from=walk to=river width=5 length=80 share=3
            link walk-plaza from=walk to=plaza width=5 length=40 share=1
            link walk-food from=walk to=food width=4 length=40 share=1
            link river-walk from=river to=walk width=5 length=80 share=1
            exit east-gate from=plaza width=8 length=50 share=1
            exit river-gate from=river width=4 length=60 share=0.6
            exit front-gate from=front width=3 length=30 share=0
            counter c-north on=north sd=0.03
            counter c-south on=south sd=0.03
            counter c-lawn on=plaza-lawn sd=0.06
            counter c-front on=lawn-front sd=0.08
            counter c-east on=east-gate sd=0.05
            camera cam-front zone=front sd=0.15
            """;

    interface Job { void run(); }

    static double time(Job j, int reps) {
        j.run();
        double[] t = new double[reps];
        for (int i = 0; i < reps; i++) {
            long a = System.nanoTime();
            j.run();
            t[i] = (System.nanoTime() - a) / 1e6;
        }
        java.util.Arrays.sort(t);
        return t[reps / 2];
    }

    static String run() {
        Venue v = Venue.parse(VENUE);
        Model m = new Model(v);
        Twin tw = Twin.simulate(m, 2, 1200, 60, -1);
        Enkf f = new Enkf();
        List<String[]> rows = new ArrayList<>();
        for (int mem : new int[]{100, 300, 1000}) {
            double t = time(() -> f.run(m, tw.reports, mem, 1200, 1, true, null), 5);
            rows.add(new String[]{"nowcast: 20 min, 20 reports", String.valueOf(mem), f("%.1f", t)});
        }
        Enkf.Run run = f.run(m, tw.reports, 300, 1200, 1, true, null);
        rows.add(new String[]{"forecast: 30 min ahead", "300", f("%.1f", time(() -> Forecast.run(m, run.members, 1200, 180, null, 2, null), 5))});
        rows.add(new String[]{"meter: scenario LP + held-out checks", "300", f("%.1f", time(() -> Meter.plan(m, run.members, 1200, 180, 30, 0.1, 3, null), 3))});
        rows.add(new String[]{"egress: clearance per member", "300", f("%.1f", time(() -> Egress.run(m, run.members, 600, null), 5))});
        rows.add(new String[]{"sensors: all subsets up to 3", "300", f("%.1f", time(() -> Sensors.best(m, run.members, 1200, 30, 180, 1, 3, 4, null), 3))});
        Random rnd = new Random(5);
        int n = 60, k = 400;
        double[][] a = new double[k][n];
        double[] b = new double[k], c = new double[n];
        for (int i = 0; i < k; i++) { for (int j = 0; j < n; j++) a[i][j] = rnd.nextDouble(); b[i] = 10 + rnd.nextDouble() * 10; }
        for (int j = 0; j < n; j++) c[j] = rnd.nextDouble();
        rows.add(new String[]{"simplex: 400 rows x 60 columns", "-", f("%.1f", time(() -> Simplex.maximise(c, a, b), 5))});
        return "Median wall-clock milliseconds (one warm-up run first):\n\n"
                + Render.table(new String[]{"stage", "members", "ms"}, rows);
    }
}
