<?php

declare(strict_types=1);

namespace Venirescope;

/** Small dense linear algebra: Cholesky factor, solves, inverse, power iteration. */
final class Linalg
{
    /**
     * Lower Cholesky factor of a symmetric positive-definite matrix, or null.
     * @param list<list<float>> $a
     * @return list<list<float>>|null
     */
    public static function cholesky(array $a): ?array
    {
        $n = count($a);
        $l = array_fill(0, $n, array_fill(0, $n, 0.0));
        for ($j = 0; $j < $n; ++$j) {
            $s = $a[$j][$j];
            for ($k = 0; $k < $j; ++$k) {
                $s -= $l[$j][$k] * $l[$j][$k];
            }
            if (!($s > 0.0) || !is_finite($s)) {
                return null;
            }
            $d = sqrt($s);
            $l[$j][$j] = $d;
            for ($i = $j + 1; $i < $n; ++$i) {
                $t = $a[$i][$j];
                for ($k = 0; $k < $j; ++$k) {
                    $t -= $l[$i][$k] * $l[$j][$k];
                }
                $l[$i][$j] = $t / $d;
            }
        }
        return $l;
    }

    /**
     * Solve (L Lᵀ) x = b.
     * @param list<list<float>> $l
     * @param list<float> $b
     * @return list<float>
     */
    public static function cholSolve(array $l, array $b): array
    {
        $n = count($l);
        $y = array_fill(0, $n, 0.0);
        for ($i = 0; $i < $n; ++$i) {
            $s = $b[$i];
            for ($k = 0; $k < $i; ++$k) {
                $s -= $l[$i][$k] * $y[$k];
            }
            $y[$i] = $s / $l[$i][$i];
        }
        $x = array_fill(0, $n, 0.0);
        for ($i = $n - 1; $i >= 0; --$i) {
            $s = $y[$i];
            for ($k = $i + 1; $k < $n; ++$k) {
                $s -= $l[$k][$i] * $x[$k];
            }
            $x[$i] = $s / $l[$i][$i];
        }
        return $x;
    }

    /**
     * Inverse of an SPD matrix from its Cholesky factor.
     * @param list<list<float>> $l
     * @return list<list<float>>
     */
    public static function cholInverse(array $l): array
    {
        $n = count($l);
        $cols = [];
        for ($j = 0; $j < $n; ++$j) {
            $e = array_fill(0, $n, 0.0);
            $e[$j] = 1.0;
            $cols[$j] = self::cholSolve($l, $e);
        }
        $inv = [];
        for ($i = 0; $i < $n; ++$i) {
            for ($j = 0; $j < $n; ++$j) {
                $inv[$i][$j] = 0.5 * ($cols[$j][$i] + $cols[$i][$j]);
            }
        }
        return $inv;
    }

    /**
     * Largest eigenvalue of a symmetric PSD matrix by power iteration.
     * @param list<list<float>> $a
     */
    public static function maxEigen(array $a, int $iters = 300): float
    {
        $n = count($a);
        if ($n === 0) {
            return 0.0;
        }
        $v = array_fill(0, $n, 1.0 / sqrt($n));
        $lambda = 0.0;
        for ($it = 0; $it < $iters; ++$it) {
            $w = self::matVec($a, $v);
            $norm = sqrt(array_sum(array_map(static fn (float $x): float => $x * $x, $w)));
            if ($norm <= 0.0) {
                return 0.0;
            }
            $new = $norm;
            $v = array_map(static fn (float $x): float => $x / $norm, $w);
            if (abs($new - $lambda) <= 1e-12 * $new) {
                return $new;
            }
            $lambda = $new;
        }
        return $lambda;
    }

    /**
     * @param list<list<float>> $a
     * @param list<float> $v
     * @return list<float>
     */
    public static function matVec(array $a, array $v): array
    {
        $out = [];
        foreach ($a as $row) {
            $s = 0.0;
            foreach ($row as $j => $x) {
                $s += $x * $v[$j];
            }
            $out[] = $s;
        }
        return $out;
    }
}
