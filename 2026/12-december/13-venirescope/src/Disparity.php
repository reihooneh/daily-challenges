<?php

declare(strict_types=1);

namespace Venirescope;

/**
 * How far each group's share of appearing jurors falls from its share of the
 * eligible population: the measures courts use (absolute and comparative
 * disparity, the Castaneda standard-deviation test, exact binomial tails),
 * a quasi-likelihood correction for term-to-term variation, and the model's
 * representation ratio with credible intervals.
 */
final class Disparity
{
    /**
     * @return list<array<string, float|int|string>>
     */
    public static function classical(Court $court): array
    {
        $pi = $court->popShares();
        $tot = $court->levelTotals();
        $S = $court->stageCount();
        $final = $tot[$S];
        $N = array_sum($final);
        $G = $court->groupCount();
        $T = count($court->terms);
        // Per-term final counts for the dispersion estimate.
        $byTerm = array_fill(0, $T, array_fill(0, $G, 0));
        foreach ($court->records as $r) {
            $byTerm[$r->term][$r->group] += $r->counts[$S];
        }
        $out = [];
        for ($g = 0; $g < $G; ++$g) {
            $o = $N > 0 ? $final[$g] / $N : 0.0;
            $sd = sqrt($pi[$g] * (1.0 - $pi[$g]) / max(1, $N));
            $z = $sd > 0 ? ($o - $pi[$g]) / $sd : 0.0;
            // Pearson dispersion across terms around the pooled share (McCullagh & Nelder §4.5).
            $x2 = 0.0;
            $used = 0;
            foreach ($byTerm as $row) {
                $n = array_sum($row);
                if ($n <= 0 || $o <= 0.0 || $o >= 1.0) {
                    continue;
                }
                $x2 += ($row[$g] - $n * $o) ** 2 / ($n * $o * (1.0 - $o));
                ++$used;
            }
            $phi = $used >= 2 ? $x2 / ($used - 1) : 1.0;
            $zq = $z / sqrt(max(1.0, $phi));
            $out[] = [
                'group' => $court->groups[$g],
                'population_share' => $pi[$g],
                'juror_share' => $o,
                'jurors' => $final[$g],
                'total_jurors' => $N,
                'absolute_disparity' => $pi[$g] - $o,
                'comparative_disparity' => ($pi[$g] - $o) / $pi[$g],
                'sd_z' => $z,
                'p_exact_under' => Mathx::binomCdf($final[$g], $N, $pi[$g]),
                'p_exact_over' => 1.0 - Mathx::binomCdf($final[$g] - 1, $N, $pi[$g]),
                'dispersion' => $phi,
                'quasi_z' => $zq,
                'p_quasi' => 2.0 * Mathx::normCdf(-abs($zq)),
                'venire_seat_gap' => $court->venire * ($o - $pi[$g]),
            ];
        }
        return $out;
    }

    /**
     * Model representation ratio RR = q/π for each group, with its posterior spread.
     * @param list<array{rate: list<list<float>>, pass: list<list<list<float>>>}> $draws
     * @return list<array<string, float|string>>
     */
    public static function model(Court $court, Funnel $fit, array $draws): array
    {
        $pi = $court->popShares();
        $q = Funnel::shares($court, $fit->pointParams());
        $rr = array_fill(0, $court->groupCount(), []);
        foreach ($draws as $d) {
            foreach (Funnel::shares($court, $d) as $g => $v) {
                $rr[$g][] = $v / $pi[$g];
            }
        }
        $out = [];
        foreach ($court->groups as $g => $name) {
            $below = count(array_filter($rr[$g], static fn (float $x): bool => $x < 1.0));
            $out[] = [
                'group' => $name,
                'population_share' => $pi[$g],
                'model_share' => $q[$g],
                'rr' => $q[$g] / $pi[$g],
                'rr_lo' => Mathx::quantile($rr[$g], 0.05),
                'rr_hi' => Mathx::quantile($rr[$g], 0.95),
                'p_under' => $rr[$g] === [] ? NAN : $below / count($rr[$g]),
            ];
        }
        return $out;
    }

    /**
     * Each group's share level by level: observed and modelled (with 90% bands).
     * @param list<array{rate: list<list<float>>, pass: list<list<list<float>>>}> $draws
     * @return array{observed: list<list<float>>, model: list<list<float>>, lo: list<list<float>>, hi: list<list<float>>}
     */
    public static function byLevel(Court $court, Funnel $fit, array $draws): array
    {
        $tot = $court->levelTotals();
        $observed = [];
        foreach ($tot as $row) {
            $s = array_sum($row);
            $observed[] = array_map(static fn (int $x): float => $s > 0 ? $x / $s : 0.0, $row);
        }
        $point = $fit->pointParams();
        $model = $lo = $hi = [];
        for ($l = 0; $l <= $court->stageCount(); ++$l) {
            $model[] = Funnel::shares($court, $point, $l);
            $col = array_fill(0, $court->groupCount(), []);
            foreach ($draws as $d) {
                foreach (Funnel::shares($court, $d, $l) as $g => $v) {
                    $col[$g][] = $v;
                }
            }
            $lo[] = array_map(static fn (array $xs): float => Mathx::quantile($xs, 0.05), $col);
            $hi[] = array_map(static fn (array $xs): float => Mathx::quantile($xs, 0.95), $col);
        }
        return ['observed' => $observed, 'model' => $model, 'lo' => $lo, 'hi' => $hi];
    }

    /**
     * What a group's under-representation means on a real panel: the predictive
     * distribution of its members on a venire and on a jury, against a fair draw.
     * @param list<array{rate: list<list<float>>, pass: list<list<list<float>>>}> $draws
     * @return list<array<string, mixed>>
     */
    public static function panels(Court $court, array $draws): array
    {
        $pi = $court->popShares();
        $out = [];
        $qs = array_map(static fn (array $d): array => Funnel::shares($court, $d), $draws);
        foreach ($court->groups as $g => $name) {
            $out[] = [
                'group' => $name,
                'jury' => self::mixture($court->jury, array_column($qs, $g)),
                'jury_fair' => Mathx::binomPmf($court->jury, $pi[$g]),
                'venire' => self::mixture($court->venire, array_column($qs, $g)),
                'venire_fair' => Mathx::binomPmf($court->venire, $pi[$g]),
            ];
        }
        return $out;
    }

    /**
     * Posterior predictive pmf: the binomial averaged over draws of the share.
     * @param list<float> $shares
     * @return list<float>
     */
    public static function mixture(int $n, array $shares): array
    {
        $acc = array_fill(0, $n + 1, 0.0);
        foreach ($shares as $q) {
            foreach (Mathx::binomPmf($n, $q) as $k => $p) {
                $acc[$k] += $p;
            }
        }
        $m = max(1, count($shares));
        return array_map(static fn (float $x): float => $x / $m, $acc);
    }

    /** @param list<float> $pmf */
    public static function pmfMean(array $pmf): float
    {
        $s = 0.0;
        foreach ($pmf as $k => $p) {
            $s += $k * $p;
        }
        return $s;
    }

    /**
     * Smallest k with P(X ≤ k) ≥ q.
     * @param list<float> $pmf
     */
    public static function pmfQuantile(array $pmf, float $q): int
    {
        $acc = 0.0;
        foreach ($pmf as $k => $p) {
            $acc += $p;
            if ($acc >= $q - 1e-12) {
                return $k;
            }
        }
        return count($pmf) - 1;
    }
}
