<?php

declare(strict_types=1);

namespace Venirescope;

/**
 * Simulation study on synthetic courts whose truth is known:
 *  - calibration of the 90% intervals for the representation ratio and for
 *    every stage's Shapley share;
 *  - accuracy of the model ratio against the raw observed ratio;
 *  - false-alarm rate of the usual SD test, the quasi-likelihood test and
 *    the model on fair courts with term-to-term noise;
 *  - how much the summons plan helps when judged against the truth.
 */
final class Validation
{
    /** @return array<string, mixed> */
    public static function run(int $reps, int $seed, int $draws = 100, ?\Closure $progress = null): array
    {
        $cover = $n = 0;
        $errModel = $errRaw = [];
        $shCover = $shN = 0;
        $shErr = [];
        $lossSq = $lossOpt = $lossProp = [];
        $improved = 0;
        for ($r = 0; $r < $reps; ++$r) {
            $sim = Simulator::make('random', $seed + $r, 4, 6, 4, 8);
            $court = $sim['court'];
            $an = new Analysis($court, $draws, $seed + 1000 + $r);
            $pi = $court->popShares();
            $qTrue = Funnel::shares($court, $sim['truth']);
            $cls = $an->classical();
            foreach ($an->model() as $g => $m) {
                $true = $qTrue[$g] / $pi[$g];
                ++$n;
                if ($true >= $m['rr_lo'] && $true <= $m['rr_hi']) {
                    ++$cover;
                }
                $errModel[] = abs($m['rr'] - $true);
                $errRaw[] = abs($cls[$g]['juror_share'] / $pi[$g] - $true);
            }
            $truePhi = (new Shapley($court, $sim['truth']))->exact();
            $sh = $an->shapley();
            foreach ($truePhi as $i => $row) {
                foreach ($row as $g => $t) {
                    ++$shN;
                    if ($t >= $sh['lo'][$i][$g] && $t <= $sh['hi'][$i][$g]) {
                        ++$shCover;
                    }
                    $shErr[] = abs($sh['phi'][$i][$g] - $t);
                }
            }
            $rem = $an->remedy();
            $judge = new Remedy($court, [$sim['truth']], $rem['jurors'], $rem['budget'], $rem['cap'], $rem['floor']);
            $ls = $judge->loss($rem['plans']['status quo']['x']);
            $lo = $judge->loss($rem['plans']['optimised']['x']);
            $lossSq[] = $ls;
            $lossOpt[] = $lo;
            $lossProp[] = $judge->loss($rem['plans']['proportional']['x']);
            if ($lo < $ls) {
                ++$improved;
            }
            if ($progress) {
                $progress('calibration', $r + 1, $reps);
            }
        }
        // False alarms on fair, overdispersed courts.
        $alarm = ['sd_test' => 0, 'quasi' => 0, 'model' => 0];
        $tests = 0;
        for ($r = 0; $r < $reps; ++$r) {
            $sim = Simulator::make('fair', $seed + 5000 + $r, 4, 6, 4, 8);
            $court = $sim['court'];
            $an = new Analysis($court, $draws, $seed + 9000 + $r);
            $pi = $court->popShares();
            $rr = array_fill(0, $court->groupCount(), []);
            foreach ($an->draws as $d) {
                foreach (Funnel::shares($court, $d) as $g => $v) {
                    $rr[$g][] = $v / $pi[$g];
                }
            }
            foreach ($an->classical() as $g => $c) {
                ++$tests;
                $alarm['sd_test'] += abs($c['sd_z']) > 1.959964 ? 1 : 0;
                $alarm['quasi'] += abs($c['quasi_z']) > 1.959964 ? 1 : 0;
                $lo = Mathx::quantile($rr[$g], 0.025);
                $hi = Mathx::quantile($rr[$g], 0.975);
                $alarm['model'] += ($lo > 1.0 || $hi < 1.0) ? 1 : 0;
            }
            if ($progress) {
                $progress('false alarms', $r + 1, $reps);
            }
        }
        $rate = static fn (int $k): float => $tests > 0 ? $k / $tests : NAN;
        return [
            'reps' => $reps,
            'rr_coverage' => $cover / max(1, $n),
            'rr_intervals' => $n,
            'rr_mae_model' => Mathx::mean($errModel),
            'rr_mae_raw' => Mathx::mean($errRaw),
            'shapley_coverage' => $shCover / max(1, $shN),
            'shapley_intervals' => $shN,
            'shapley_mae' => Mathx::mean($shErr),
            'loss_status_quo' => Mathx::quantile($lossSq, 0.5),
            'loss_proportional' => Mathx::quantile($lossProp, 0.5),
            'loss_optimised' => Mathx::quantile($lossOpt, 0.5),
            'plans_improved' => $improved,
            'false_alarm_tests' => $tests,
            'false_alarm_sd' => $rate($alarm['sd_test']),
            'false_alarm_quasi' => $rate($alarm['quasi']),
            'false_alarm_model' => $rate($alarm['model']),
        ];
    }

    /** 95% binomial interval (Wilson) for a rate, to print beside coverage numbers. */
    public static function wilson(float $p, int $n): array
    {
        if ($n <= 0) {
            return [NAN, NAN];
        }
        $z = 1.959964;
        $den = 1 + $z * $z / $n;
        $mid = ($p + $z * $z / (2 * $n)) / $den;
        $half = $z * sqrt($p * (1 - $p) / $n + $z * $z / (4 * $n * $n)) / $den;
        return [$mid - $half, $mid + $half];
    }
}
