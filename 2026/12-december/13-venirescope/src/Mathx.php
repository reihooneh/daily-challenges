<?php

declare(strict_types=1);

namespace Venirescope;

/**
 * Special functions and distributions, written out so every number the tool
 * prints can be traced to a formula with a reference (see HOW-IT-WORKS.md).
 */
final class Mathx
{
    private const LANCZOS = [
        0.99999999999980993, 676.5203681218851, -1259.1392167224028,
        771.32342877765313, -176.61502916214059, 12.507343278686905,
        -0.13857109526572012, 9.9843695780195716e-6, 1.5056327351493116e-7,
    ];

    /** ln Γ(x) for x > 0 (Lanczos, g = 7, n = 9; about 1e-15 relative). */
    public static function lgamma(float $x): float
    {
        if (!($x > 0.0)) {
            throw new \DomainException('lgamma needs x > 0');
        }
        if ($x < 0.5) {
            // Reflection keeps the series in its accurate range.
            return log(M_PI / sin(M_PI * $x)) - self::lgamma(1.0 - $x);
        }
        $x -= 1.0;
        $a = self::LANCZOS[0];
        for ($i = 1; $i < 9; ++$i) {
            $a += self::LANCZOS[$i] / ($x + $i);
        }
        $t = $x + 7.5;
        return 0.5 * log(2.0 * M_PI) + ($x + 0.5) * log($t) - $t + log($a);
    }

    /** ψ(x), the digamma function, by recurrence then the asymptotic series (AS 103). */
    public static function digamma(float $x): float
    {
        if (!($x > 0.0)) {
            throw new \DomainException('digamma needs x > 0');
        }
        $r = 0.0;
        while ($x < 10.0) {
            $r -= 1.0 / $x;
            $x += 1.0;
        }
        $f = 1.0 / ($x * $x);
        return $r + log($x) - 0.5 / $x
            - $f * (1.0 / 12 - $f * (1.0 / 120 - $f * (1.0 / 252 - $f * (1.0 / 240 - $f / 132))));
    }

    /** ψ₁(x), the trigamma function (AS 121 style recurrence plus Bernoulli series). */
    public static function trigamma(float $x): float
    {
        if (!($x > 0.0)) {
            throw new \DomainException('trigamma needs x > 0');
        }
        $r = 0.0;
        while ($x < 10.0) {
            $r += 1.0 / ($x * $x);
            $x += 1.0;
        }
        $f = 1.0 / ($x * $x);
        return $r + (1.0 / $x) * (1.0 + 0.5 / $x
            + $f * (1.0 / 6 - $f * (1.0 / 30 - $f * (1.0 / 42 - $f * (1.0 / 30 - $f * 5.0 / 66)))));
    }

    /** ln Γ(c+m) − ln Γ(c) for integer m ≥ 0: an exact sum when m is small. */
    public static function lgammaDiff(int $m, float $c): float
    {
        if ($m <= 0) {
            return 0.0;
        }
        if ($m <= 24) {
            $s = 0.0;
            for ($k = 0; $k < $m; ++$k) {
                $s += log($c + $k);
            }
            return $s;
        }
        return self::lgamma($c + $m) - self::lgamma($c);
    }

    /** ψ(c+m) − ψ(c) = Σ_{k<m} 1/(c+k). */
    public static function digammaDiff(int $m, float $c): float
    {
        if ($m <= 0) {
            return 0.0;
        }
        if ($m <= 24) {
            $s = 0.0;
            for ($k = 0; $k < $m; ++$k) {
                $s += 1.0 / ($c + $k);
            }
            return $s;
        }
        return self::digamma($c + $m) - self::digamma($c);
    }

    /** ψ₁(c) − ψ₁(c+m) = Σ_{k<m} 1/(c+k)² (always ≥ 0). */
    public static function trigammaDiff(int $m, float $c): float
    {
        if ($m <= 0) {
            return 0.0;
        }
        if ($m <= 24) {
            $s = 0.0;
            for ($k = 0; $k < $m; ++$k) {
                $s += 1.0 / (($c + $k) * ($c + $k));
            }
            return $s;
        }
        return max(0.0, self::trigamma($c) - self::trigamma($c + $m));
    }

    public static function logistic(float $eta): float
    {
        if ($eta >= 0.0) {
            return 1.0 / (1.0 + exp(-$eta));
        }
        $e = exp($eta);
        return $e / (1.0 + $e);
    }

    public static function logit(float $p): float
    {
        $p = min(1.0 - 1e-12, max(1e-12, $p));
        return log($p / (1.0 - $p));
    }

    /** Regularised lower incomplete gamma P(a, x) (series / Lentz continued fraction). */
    public static function gammaP(float $a, float $x): float
    {
        if ($x <= 0.0) {
            return 0.0;
        }
        if ($x < $a + 1.0) {
            $ap = $a;
            $sum = $del = 1.0 / $a;
            for ($n = 0; $n < 1000; ++$n) {
                $ap += 1.0;
                $del *= $x / $ap;
                $sum += $del;
                if (abs($del) < abs($sum) * 1e-16) {
                    break;
                }
            }
            return $sum * exp(-$x + $a * log($x) - self::lgamma($a));
        }
        return 1.0 - self::gammaQcf($a, $x);
    }

    public static function gammaQ(float $a, float $x): float
    {
        if ($x <= 0.0) {
            return 1.0;
        }
        if ($x < $a + 1.0) {
            return 1.0 - self::gammaP($a, $x);
        }
        return self::gammaQcf($a, $x);
    }

    private static function gammaQcf(float $a, float $x): float
    {
        $tiny = 1e-300;
        $b = $x + 1.0 - $a;
        $c = 1.0 / $tiny;
        $d = 1.0 / $b;
        $h = $d;
        for ($i = 1; $i < 1000; ++$i) {
            $an = -$i * ($i - $a);
            $b += 2.0;
            $d = $an * $d + $b;
            if (abs($d) < $tiny) {
                $d = $tiny;
            }
            $c = $b + $an / $c;
            if (abs($c) < $tiny) {
                $c = $tiny;
            }
            $d = 1.0 / $d;
            $del = $d * $c;
            $h *= $del;
            if (abs($del - 1.0) < 1e-16) {
                break;
            }
        }
        return exp(-$x + $a * log($x) - self::lgamma($a)) * $h;
    }

    /** Standard normal CDF through erfc(x) = Q(1/2, x²). */
    public static function normCdf(float $z): float
    {
        if (is_nan($z)) {
            return NAN;
        }
        $q = 0.5 * self::gammaQ(0.5, 0.5 * $z * $z);
        return $z >= 0.0 ? 1.0 - $q : $q;
    }

    /** Standard normal quantile (Acklam's rational approximation + one Halley step). */
    public static function normQuantile(float $p): float
    {
        if (!($p > 0.0 && $p < 1.0)) {
            throw new \DomainException('normQuantile needs 0 < p < 1');
        }
        $a = [-3.969683028665376e+01, 2.209460984245205e+02, -2.759285104469687e+02, 1.383577518672690e+02, -3.066479806614716e+01, 2.506628277459239e+00];
        $b = [-5.447609879822406e+01, 1.615858368580409e+02, -1.556989798598866e+02, 6.680131188771972e+01, -1.328068155288572e+01];
        $c = [-7.784894002430293e-03, -3.223964580411365e-01, -2.400758277161838e+00, -2.549732539343734e+00, 4.374664141464968e+00, 2.938163982698783e+00];
        $d = [7.784695709041462e-03, 3.224671290700398e-01, 2.445134137142996e+00, 3.754408661907416e+00];
        $pl = 0.02425;
        if ($p < $pl) {
            $q = sqrt(-2 * log($p));
            $x = ((((($c[0] * $q + $c[1]) * $q + $c[2]) * $q + $c[3]) * $q + $c[4]) * $q + $c[5])
                / (((($d[0] * $q + $d[1]) * $q + $d[2]) * $q + $d[3]) * $q + 1);
        } elseif ($p <= 1 - $pl) {
            $q = $p - 0.5;
            $r = $q * $q;
            $x = ((((($a[0] * $r + $a[1]) * $r + $a[2]) * $r + $a[3]) * $r + $a[4]) * $r + $a[5]) * $q
                / ((((($b[0] * $r + $b[1]) * $r + $b[2]) * $r + $b[3]) * $r + $b[4]) * $r + 1);
        } else {
            $q = sqrt(-2 * log(1 - $p));
            $x = -((((($c[0] * $q + $c[1]) * $q + $c[2]) * $q + $c[3]) * $q + $c[4]) * $q + $c[5])
                / (((($d[0] * $q + $d[1]) * $q + $d[2]) * $q + $d[3]) * $q + 1);
        }
        $e = self::normCdf($x) - $p;
        $u = $e * sqrt(2 * M_PI) * exp($x * $x / 2);
        return $x - $u / (1 + $x * $u / 2);
    }

    /** Student t CDF with ν degrees of freedom, through the incomplete beta. */
    public static function tCdf(float $t, float $nu): float
    {
        $x = $nu / ($nu + $t * $t);
        $tail = 0.5 * self::betaInc($x, $nu / 2.0, 0.5);
        return $t >= 0 ? 1.0 - $tail : $tail;
    }

    /** Student t quantile by bisection on the CDF (60 halvings). */
    public static function tQuantile(float $p, float $nu): float
    {
        if (!($p > 0.0 && $p < 1.0) || !($nu > 0.0)) {
            throw new \DomainException('tQuantile needs 0 < p < 1 and ν > 0');
        }
        $lo = -1e3;
        $hi = 1e3;
        for ($i = 0; $i < 100; ++$i) {
            $mid = 0.5 * ($lo + $hi);
            if (self::tCdf($mid, $nu) < $p) {
                $lo = $mid;
            } else {
                $hi = $mid;
            }
        }
        return 0.5 * ($lo + $hi);
    }

    /** Upper tail of a χ² with k degrees of freedom. */
    public static function chi2Sf(float $x, float $k): float
    {
        return $x <= 0.0 ? 1.0 : self::gammaQ($k / 2.0, $x / 2.0);
    }

    /** Regularised incomplete beta I_x(a, b) (continued fraction, Numerical Recipes §6.4). */
    public static function betaInc(float $x, float $a, float $b): float
    {
        if ($x <= 0.0) {
            return 0.0;
        }
        if ($x >= 1.0) {
            return 1.0;
        }
        $lbt = self::lgamma($a + $b) - self::lgamma($a) - self::lgamma($b) + $a * log($x) + $b * log(1.0 - $x);
        if ($x < ($a + 1.0) / ($a + $b + 2.0)) {
            return exp($lbt) * self::betaCf($x, $a, $b) / $a;
        }
        return 1.0 - exp($lbt) * self::betaCf(1.0 - $x, $b, $a) / $b;
    }

    private static function betaCf(float $x, float $a, float $b): float
    {
        $tiny = 1e-300;
        $qab = $a + $b;
        $qap = $a + 1.0;
        $qam = $a - 1.0;
        $c = 1.0;
        $d = 1.0 - $qab * $x / $qap;
        if (abs($d) < $tiny) {
            $d = $tiny;
        }
        $d = 1.0 / $d;
        $h = $d;
        for ($m = 1; $m <= 10000; ++$m) {
            $m2 = 2 * $m;
            $aa = $m * ($b - $m) * $x / (($qam + $m2) * ($a + $m2));
            $d = 1.0 + $aa * $d;
            $d = abs($d) < $tiny ? $tiny : $d;
            $c = 1.0 + $aa / $c;
            $c = abs($c) < $tiny ? $tiny : $c;
            $d = 1.0 / $d;
            $h *= $d * $c;
            $aa = -($a + $m) * ($qab + $m) * $x / (($a + $m2) * ($qap + $m2));
            $d = 1.0 + $aa * $d;
            $d = abs($d) < $tiny ? $tiny : $d;
            $c = 1.0 + $aa / $c;
            $c = abs($c) < $tiny ? $tiny : $c;
            $d = 1.0 / $d;
            $del = $d * $c;
            $h *= $del;
            if (abs($del - 1.0) < 1e-15) {
                break;
            }
        }
        return $h;
    }

    /** P(X ≤ k) for X ~ Binomial(n, p), exact via the incomplete beta identity. */
    public static function binomCdf(int $k, int $n, float $p): float
    {
        if ($k < 0) {
            return 0.0;
        }
        if ($k >= $n) {
            return 1.0;
        }
        if ($p <= 0.0) {
            return 1.0;
        }
        if ($p >= 1.0) {
            return 0.0;
        }
        return self::betaInc(1.0 - $p, (float) ($n - $k), (float) ($k + 1));
    }

    /**
     * Whole binomial pmf for 0..n (n ≤ a few thousand), built in log space.
     * @return list<float>
     */
    public static function binomPmf(int $n, float $p): array
    {
        $out = [];
        if ($p <= 0.0 || $p >= 1.0) {
            for ($k = 0; $k <= $n; ++$k) {
                $out[] = ($p <= 0.0 ? ($k === 0 ? 1.0 : 0.0) : ($k === $n ? 1.0 : 0.0));
            }
            return $out;
        }
        $lp = log($p);
        $lq = log1p(-$p);
        $lnf = self::lgamma($n + 1.0);
        for ($k = 0; $k <= $n; ++$k) {
            $out[] = exp($lnf - self::lgamma($k + 1.0) - self::lgamma($n - $k + 1.0) + $k * $lp + ($n - $k) * $lq);
        }
        return $out;
    }

    /**
     * Quantile of a sample (type 7, as R's default).
     * @param list<float> $xs
     */
    public static function quantile(array $xs, float $q): float
    {
        $n = count($xs);
        if ($n === 0) {
            return NAN;
        }
        sort($xs);
        $h = ($n - 1) * $q;
        $lo = (int) floor($h);
        $hi = min($n - 1, $lo + 1);
        return $xs[$lo] + ($h - $lo) * ($xs[$hi] - $xs[$lo]);
    }

    /** @param list<float> $xs */
    public static function mean(array $xs): float
    {
        return $xs === [] ? NAN : array_sum($xs) / count($xs);
    }
}
