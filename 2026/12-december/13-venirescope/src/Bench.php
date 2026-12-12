<?php

declare(strict_types=1);

namespace Venirescope;

/** Wall-clock timings for the main steps on synthetic courts of growing size. */
final class Bench
{
    public static function run(int $seed): string
    {
        $rows = [];
        foreach ([[4, 6, 8], [5, 12, 12], [6, 24, 16], [8, 30, 20]] as [$g, $a, $t]) {
            $sim = Simulator::make('random', $seed, $g, $a, 5, $t);
            $text = $sim['court']->toText();
            $t0 = hrtime(true);
            $court = Court::parse($text);
            $t1 = hrtime(true);
            $fit = Funnel::fit($court);
            $t2 = hrtime(true);
            $draws = $fit->draws(new Rng($seed), 200);
            $t3 = hrtime(true);
            (new Shapley($court, $fit->pointParams(), true))->exact();
            $t4 = hrtime(true);
            Shapley::intervals($court, $draws);
            $t5 = hrtime(true);
            $now = Remedy::statusQuo($court);
            $cap = array_map(static fn (array $row): float => 0.05 * array_sum($row), $court->pop);
            foreach ($cap as $i => $cv) {
                $cap[$i] = max($cv, $now[$i]);
            }
            $rm = new Remedy($court, $draws, Remedy::currentYield($court), array_sum($now), $cap);
            $sol = $rm->solveContinuous();
            $rm->round($sol['x']);
            $t6 = hrtime(true);
            $ms = static fn (int $a, int $b): string => number_format(($b - $a) / 1e6, 0) . ' ms';
            $rows[] = [
                "$g × $a × $t",
                (string) count($court->records),
                $ms($t0, $t1),
                $ms($t1, $t2),
                $ms($t2, $t3),
                $ms($t3, $t4),
                $ms($t4, $t5),
                $ms($t5, $t6),
            ];
        }
        return "Timings (groups × areas × terms, 5 stages; PHP " . PHP_VERSION . ")\n\n"
            . TextReport::table(['court', 'records', 'parse', 'fit', '200 draws', 'split Shapley (12 players)', 'Shapley × 200 draws', 'remedy'], $rows);
    }
}
