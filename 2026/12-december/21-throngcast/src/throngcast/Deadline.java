package throngcast;

/** A wall-clock budget: long computations call {@link #check()} and stop cleanly when it runs out. */
final class Deadline {
    private final long end;

    Deadline(double seconds) {
        if (!(seconds > 0) || seconds > 3600) throw new IllegalArgumentException("time budget must be 0..3600 s");
        end = System.nanoTime() + (long) (seconds * 1e9);
    }

    void check() {
        if (System.nanoTime() > end) throw new IllegalStateException("time budget exceeded; try fewer members or a shorter horizon");
    }
}
