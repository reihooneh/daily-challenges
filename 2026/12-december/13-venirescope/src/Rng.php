<?php

declare(strict_types=1);

namespace Venirescope;

/** Seeded random numbers on PHP's built-in xoshiro256** engine, so every run is reproducible. */
final class Rng
{
    private \Random\Randomizer $r;
    private ?float $spare = null;

    public function __construct(int $seed)
    {
        $this->r = new \Random\Randomizer(new \Random\Engine\Xoshiro256StarStar($seed));
    }

    /** Uniform on the open interval (0, 1). */
    public function uniform(): float
    {
        do {
            $u = $this->r->nextFloat();
        } while ($u <= 0.0);
        return $u;
    }

    /** Standard normal (Marsaglia polar method). */
    public function normal(): float
    {
        if ($this->spare !== null) {
            $z = $this->spare;
            $this->spare = null;
            return $z;
        }
        do {
            $u = 2.0 * $this->uniform() - 1.0;
            $v = 2.0 * $this->uniform() - 1.0;
            $s = $u * $u + $v * $v;
        } while ($s >= 1.0 || $s === 0.0);
        $m = sqrt(-2.0 * log($s) / $s);
        $this->spare = $v * $m;
        return $u * $m;
    }

    /** Gamma(shape, 1) by Marsaglia and Tsang (2000), with the shape < 1 boost. */
    public function gamma(float $shape): float
    {
        if (!($shape > 0.0)) {
            throw new \DomainException('gamma shape must be positive');
        }
        if ($shape < 1.0) {
            return $this->gamma($shape + 1.0) * $this->uniform() ** (1.0 / $shape);
        }
        $d = $shape - 1.0 / 3.0;
        $c = 1.0 / sqrt(9.0 * $d);
        while (true) {
            do {
                $x = $this->normal();
                $v = 1.0 + $c * $x;
            } while ($v <= 0.0);
            $v = $v * $v * $v;
            $u = $this->uniform();
            if (log($u) < 0.5 * $x * $x + $d - $d * $v + $d * log($v)) {
                return $d * $v;
            }
        }
    }

    public function beta(float $a, float $b): float
    {
        $x = $this->gamma($a);
        $y = $this->gamma($b);
        return $x / ($x + $y);
    }

    /**
     * Binomial(n, p) by exact inversion, searching outward from the mode so the
     * cost is O(√(npq)) and nothing underflows.
     */
    public function binomial(int $n, float $p): int
    {
        if ($n <= 0 || $p <= 0.0) {
            return 0;
        }
        if ($p >= 1.0) {
            return $n;
        }
        if ($n <= 40) {
            $k = 0;
            for ($i = 0; $i < $n; ++$i) {
                if ($this->r->nextFloat() < $p) {
                    ++$k;
                }
            }
            return $k;
        }
        $mode = (int) min($n, floor(($n + 1) * $p));
        $lq = log1p(-$p);
        $lp = log($p);
        $lnf = Mathx::lgamma($n + 1.0);
        $pmf = static fn (int $k): float => exp($lnf - Mathx::lgamma($k + 1.0) - Mathx::lgamma($n - $k + 1.0) + $k * $lp + ($n - $k) * $lq);
        $u = $this->uniform();
        $pm = $pmf($mode);
        $acc = $pm;
        if ($u <= $acc) {
            return $mode;
        }
        $lo = $mode;
        $hi = $mode;
        $plo = $pm;
        $phi = $pm;
        $ratio = $p / (1.0 - $p);
        while ($lo > 0 || $hi < $n) {
            if ($hi < $n) {
                $phi *= ($n - $hi) / ($hi + 1.0) * $ratio;
                ++$hi;
                $acc += $phi;
                if ($u <= $acc) {
                    return $hi;
                }
            }
            if ($lo > 0) {
                $plo *= $lo / ($n - $lo + 1.0) / $ratio;
                --$lo;
                $acc += $plo;
                if ($u <= $acc) {
                    return $lo;
                }
            }
        }
        return $mode;
    }

    public function int(int $lo, int $hi): int
    {
        return $this->r->getInt($lo, $hi);
    }
}
