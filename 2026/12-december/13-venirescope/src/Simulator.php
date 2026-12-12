<?php

declare(strict_types=1);

namespace Venirescope;

/**
 * Synthetic courts with a known truth, for the example file, the tests and
 * the validation study. Nothing here is real data.
 */
final class Simulator
{
    private const STAGES = ['delivered', 'responded', 'qualified', 'available', 'appeared', 'sworn_in', 'stayed', 'seated'];
    private const AREAS = ['Riverside', 'Northgate', 'Old_Town', 'Eastfield', 'Hillcrest', 'Mill_Creek', 'Harbor', 'Westbrook', 'Cedar_Park', 'Lakeview', 'Southmoor', 'Granary'];

    /**
     * @param 'riverbend'|'random'|'fair' $scenario
     * @return array{court: Court, truth: array{rate: list<list<float>>, pass: list<list<list<float>>>}, kappa: list<float>}
     */
    public static function make(string $scenario, int $seed, int $groups = 4, int $areas = 6, int $stages = 5, int $terms = 8, int $perTerm = 2500): array
    {
        $rng = new Rng($seed);
        $c = new Court();
        if ($scenario === 'riverbend') {
            $groups = 5;
            $areas = 8;
            $stages = 5;
            $c->name = 'Riverbend County Circuit Court (fictional)';
            $c->groups = ['Black', 'Hispanic', 'Asian', 'White', 'Other'];
            $base = [0.15, 0.21, 0.08, 0.51, 0.05];
            $coverage = [0.90, 0.86, 0.95, 1.0, 0.92];
        } else {
            $c->name = $scenario === 'fair' ? 'Synthetic fair court' : 'Synthetic court ' . $seed;
            $c->groups = [];
            $base = [];
            $coverage = [];
            for ($g = 0; $g < $groups; ++$g) {
                $c->groups[] = 'G' . ($g + 1);
                $base[] = 0.5 + $rng->uniform();
                $coverage[] = $scenario === 'fair' ? 1.0 : 0.8 + 0.2 * $rng->uniform();
            }
            $sum = array_sum($base);
            $base = array_map(static fn (float $b): float => $b / $sum, $base);
        }
        $c->stages = array_slice(self::STAGES, 0, $stages);
        $c->areas = [];
        for ($a = 0; $a < $areas; ++$a) {
            $c->areas[] = $a < count(self::AREAS) ? self::AREAS[$a] : 'Area' . ($a + 1);
        }
        // Residential segregation: each area's mix is a Dirichlet draw around the county mix.
        $poverty = [];
        $c->pop = [];
        for ($a = 0; $a < $areas; ++$a) {
            $size = 8000 + (int) (52000 * $rng->uniform());
            $w = [];
            foreach ($base as $b) {
                $w[] = $rng->gamma(4.0 * $b * count($base));
            }
            $sw = array_sum($w);
            $row = [];
            foreach ($w as $x) {
                $row[] = max(50, (int) round($size * $x / $sw));
            }
            $c->pop[] = $row;
            $poverty[] = $rng->uniform();
        }
        // Truth for the funnel.
        $mu = [];
        $beta = [];
        $gamma = [];
        $kappa = [];
        $baseRates = [0.88, 0.72, 0.9, 0.82, 0.9, 0.95, 0.95, 0.9];
        $rb = [
            [-0.30, -0.25, -0.05, 0.0, -0.1],
            [-0.45, -0.40, -0.10, 0.0, -0.2],
            [-0.05, -0.35, -0.15, 0.0, 0.0],
            [-0.25, -0.30, -0.10, 0.0, -0.1],
            [-0.20, -0.10, 0.0, 0.0, 0.0],
        ];
        for ($s = 0; $s < $stages; ++$s) {
            $mu[] = Mathx::logit($baseRates[$s]) + ($scenario === 'random' ? 0.4 * $rng->normal() : 0.0);
            $bs = [];
            for ($g = 0; $g < $groups; ++$g) {
                $bs[] = match ($scenario) {
                    'riverbend' => $rb[$s][$g],
                    'random' => 0.35 * $rng->normal(),
                    default => 0.0,
                };
            }
            $beta[] = $bs;
            $gs = [];
            for ($a = 0; $a < $areas; ++$a) {
                $gs[] = match ($scenario) {
                    'riverbend' => ($s < 2 ? -0.9 : -0.3) * ($poverty[$a] - 0.5),
                    'random' => 0.3 * $rng->normal(),
                    default => 0.0,
                };
            }
            $gamma[] = $gs;
            $kappa[] = match ($scenario) {
                'riverbend' => [150.0, 80.0, 400.0, 120.0, INF][$s] ?? 200.0,
                'random' => $rng->uniform() < 0.3 ? INF : exp(log(30.0) + (log(500.0) - log(30.0)) * $rng->uniform()),
                default => 40.0 + 160.0 * $rng->uniform(),
            };
        }
        $totalPop = array_sum(array_map('array_sum', $c->pop));
        $baseRate = $perTerm / $totalPop;
        $truth = ['rate' => [], 'pass' => []];
        for ($a = 0; $a < $areas; ++$a) {
            $areaFactor = $scenario === 'fair' ? 1.0 : 0.8 + 0.4 * $rng->uniform();
            $row = [];
            for ($g = 0; $g < $groups; ++$g) {
                $row[] = min(0.5, $baseRate * $areaFactor * $coverage[$g]);
            }
            $truth['rate'][] = $row;
        }
        for ($s = 0; $s < $stages; ++$s) {
            $m = [];
            for ($a = 0; $a < $areas; ++$a) {
                $row = [];
                for ($g = 0; $g < $groups; ++$g) {
                    $row[] = Mathx::logistic($mu[$s] + $beta[$s][$g] + $gamma[$s][$a]);
                }
                $m[] = $row;
            }
            $truth['pass'][] = $m;
        }
        $c->terms = [];
        $c->records = [];
        // Term shocks shared by every area: a bad mail-out or a holiday term
        // hits one group across the whole county at once.
        $shock = $scenario === 'riverbend' ? 0.10 : 0.12;
        for ($t = 0; $t < $terms; ++$t) {
            $c->terms[] = sprintf('%d-T%d', 2024 + intdiv($t, 4), $t % 4 + 1);
            $rateShock = [];
            $passShock = [];
            for ($g = 0; $g < $groups; ++$g) {
                $rateShock[$g] = exp(0.5 * $shock * $rng->normal());
                for ($s = 0; $s < $stages; ++$s) {
                    $passShock[$s][$g] = $shock * $rng->normal();
                }
            }
            for ($a = 0; $a < $areas; ++$a) {
                for ($g = 0; $g < $groups; ++$g) {
                    $n = $rng->binomial($c->pop[$a][$g], min(0.9, $truth['rate'][$a][$g] * $rateShock[$g]));
                    $counts = [$n];
                    for ($s = 0; $s < $stages; ++$s) {
                        $p = Mathx::logistic(Mathx::logit($truth['pass'][$s][$a][$g]) + $passShock[$s][$g]);
                        if (is_finite($kappa[$s])) {
                            $p = $rng->beta($p * $kappa[$s], (1.0 - $p) * $kappa[$s]);
                        }
                        $n = $rng->binomial($n, $p);
                        $counts[] = $n;
                    }
                    $c->records[] = new Record($t, $a, $g, $counts);
                }
            }
        }
        return ['court' => $c, 'truth' => $truth, 'kappa' => $kappa];
    }
}
