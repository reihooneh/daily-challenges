<?php

declare(strict_types=1);

namespace Venirescope;

/**
 * Splits a group's under-representation between the stages of the funnel
 * with the Shapley value of a cooperative game (Shorrocks 2013).
 *
 * Each stage is a "player". When a player is off, its stage treats everyone
 * the same (the population-weighted average pass rate); when on, it behaves
 * as fitted. The game's value for a set F of stages switched on is
 *     v(F) = ln( q_g(F) / π_g ),
 * the log representation ratio of the group. With every stage off, q = π
 * exactly, so v(∅) = 0 and the Shapley values add up to ln RR.
 *
 * In "split" mode each stage is two players: its group effect (different
 * groups pass at different rates in the same area) and its geography effect
 * (areas differ), so the shortfall can be pinned on, say, undeliverable mail
 * in poorer areas versus excusals that hit one group everywhere.
 */
final class Shapley
{
    public const EXACT_LIMIT = 14;

    /** @var list<string> */
    public array $players = [];
    /** @var list<array{0:int,1:int}> stage and kind (0 = whole stage, 1 = group part, 2 = geography part) */
    private array $role = [];
    /** @var list<array<int, list<list<float>>>> per stage: [state] => factor[a][g], state = 2·groupOn + geoOn */
    private array $tables = [];
    /** @var list<float> */
    private array $pi;
    private int $A;
    private int $G;
    private int $S;

    /** @param array{rate: list<list<float>>, pass: list<list<list<float>>>} $params */
    public function __construct(private readonly Court $court, array $params, public readonly bool $split = false)
    {
        $this->pi = $court->popShares();
        $this->A = $court->areaCount();
        $this->G = $court->groupCount();
        $layers = array_merge([$params['rate']], $params['pass']);
        $this->S = count($layers);
        $names = array_merge(['summons'], $court->stages);
        foreach ($layers as $s => $f) {
            $this->tables[] = $this->neutralTables($f);
            if ($split) {
                $this->players[] = $names[$s] . ':group';
                $this->role[] = [$s, 1];
                $this->players[] = $names[$s] . ':area';
                $this->role[] = [$s, 2];
            } else {
                $this->players[] = $names[$s];
                $this->role[] = [$s, 0];
            }
        }
    }

    /**
     * @param list<list<float>> $f factor[a][g]
     * @return array<int, list<list<float>>>
     */
    private function neutralTables(array $f): array
    {
        $N = $this->court->pop;
        $byArea = [];
        $byGroup = array_fill(0, $this->G, 0.0);
        $wGroup = array_fill(0, $this->G, 0.0);
        $all = 0.0;
        $wAll = 0.0;
        foreach ($N as $a => $row) {
            $s = 0.0;
            $w = 0.0;
            foreach ($row as $g => $n) {
                $s += $n * $f[$a][$g];
                $w += $n;
                $byGroup[$g] += $n * $f[$a][$g];
                $wGroup[$g] += $n;
            }
            $byArea[$a] = $w > 0 ? $s / $w : 0.0;
            $all += $s;
            $wAll += $w;
        }
        $mean = $all / $wAll;
        $t = [];
        for ($state = 0; $state < 4; ++$state) {
            $grpOn = ($state & 2) !== 0;
            $geoOn = ($state & 1) !== 0;
            $m = [];
            for ($a = 0; $a < $this->A; ++$a) {
                $row = [];
                for ($g = 0; $g < $this->G; ++$g) {
                    $row[] = match (true) {
                        $grpOn && $geoOn => $f[$a][$g],
                        $geoOn => $byArea[$a],
                        $grpOn => $byGroup[$g] / $wGroup[$g],
                        default => $mean,
                    };
                }
                $m[] = $row;
            }
            $t[$state] = $m;
        }
        return $t;
    }

    public function count(): int
    {
        return count($this->players);
    }

    /**
     * State (0..3) of every stage for a coalition bitmask.
     * @return list<int>
     */
    private function states(int $mask): array
    {
        $st = array_fill(0, $this->S, 0);
        foreach ($this->role as $i => [$s, $kind]) {
            if (($mask >> $i) & 1) {
                $st[$s] |= $kind === 0 ? 3 : ($kind === 1 ? 2 : 1);
            }
        }
        return $st;
    }

    /**
     * Product of stage factors for every (area, group) under the given stage states.
     * @param list<int> $states
     * @return list<list<float>>
     */
    private function product(array $states): array
    {
        $P = [];
        for ($a = 0; $a < $this->A; ++$a) {
            $row = array_fill(0, $this->G, 1.0);
            for ($s = 0; $s < $this->S; ++$s) {
                $t = $this->tables[$s][$states[$s]][$a];
                for ($g = 0; $g < $this->G; ++$g) {
                    $row[$g] *= $t[$g];
                }
            }
            $P[] = $row;
        }
        return $P;
    }

    /**
     * ln(q_g/π_g) for every group from a product table.
     * @param list<list<float>> $P
     * @return list<float>
     */
    private function values(array $P): array
    {
        $y = array_fill(0, $this->G, 0.0);
        foreach ($this->court->pop as $a => $row) {
            foreach ($row as $g => $n) {
                $y[$g] += $n * $P[$a][$g];
            }
        }
        $sum = array_sum($y);
        $v = [];
        foreach ($y as $g => $x) {
            $v[] = $x > 0 && $sum > 0 ? log($x / $sum / $this->pi[$g]) : -INF;
        }
        return $v;
    }

    /** @return list<float> v(F) for one coalition (all groups) */
    public function value(int $mask): array
    {
        return $this->values($this->product($this->states($mask)));
    }

    /**
     * v(F) for every coalition, walked in Gray-code order so each step
     * changes one stage's factor (a multiply and a divide per cell), with
     * an exact recomputation every 256 steps to stop rounding drift.
     * @return list<list<float>>
     */
    public function allValues(): array
    {
        $n = $this->count();
        if ($n > self::EXACT_LIMIT) {
            throw new \LengthException("exact Shapley is limited to " . self::EXACT_LIMIT . " players");
        }
        $total = 1 << $n;
        $v = array_fill(0, $total, []);
        $mask = 0;
        $states = $this->states(0);
        $P = $this->product($states);
        $v[0] = $this->values($P);
        for ($i = 1; $i < $total; ++$i) {
            $bit = 0;
            while ((($i >> $bit) & 1) === 0) {
                ++$bit;
            }
            $mask ^= 1 << $bit;
            $new = $this->states($mask);
            $s = $this->role[$bit][0];
            if (($i & 255) === 0) {
                $P = $this->product($new);
            } else {
                $old = $this->tables[$s][$states[$s]];
                $cur = $this->tables[$s][$new[$s]];
                for ($a = 0; $a < $this->A; ++$a) {
                    for ($g = 0; $g < $this->G; ++$g) {
                        $P[$a][$g] *= $cur[$a][$g] / $old[$a][$g];
                    }
                }
            }
            $states = $new;
            $v[$mask] = $this->values($P);
        }
        return $v;
    }

    /**
     * Exact Shapley values: φ_i = Σ_{F∌i} |F|!(n−|F|−1)!/n! · (v(F∪i) − v(F)).
     * @return list<list<float>> [player][group]
     */
    public function exact(): array
    {
        $n = $this->count();
        $v = $this->allValues();
        $w = [];
        for ($k = 0; $k < $n; ++$k) {
            $w[$k] = exp(Mathx::lgamma($k + 1.0) + Mathx::lgamma($n - $k + 0.0) - Mathx::lgamma($n + 1.0));
        }
        $phi = array_fill(0, $n, array_fill(0, $this->G, 0.0));
        $total = 1 << $n;
        for ($mask = 0; $mask < $total; ++$mask) {
            $k = self::popcount($mask);
            for ($i = 0; $i < $n; ++$i) {
                if (($mask >> $i) & 1) {
                    continue;
                }
                $with = $v[$mask | (1 << $i)];
                foreach ($v[$mask] as $g => $x) {
                    $phi[$i][$g] += $w[$k] * ($with[$g] - $x);
                }
            }
        }
        return $phi;
    }

    /**
     * Shapley by averaging marginal contributions over every n! ordering:
     * the definition itself, used to check exact() (n ≤ 8).
     * @return list<list<float>>
     */
    public function bruteForce(): array
    {
        $n = $this->count();
        if ($n > 8) {
            throw new \LengthException('brute force is limited to 8 players');
        }
        $phi = array_fill(0, $n, array_fill(0, $this->G, 0.0));
        $count = 0;
        foreach (self::permutations(range(0, $n - 1)) as $perm) {
            ++$count;
            $mask = 0;
            $prev = $this->value(0);
            foreach ($perm as $i) {
                $mask |= 1 << $i;
                $cur = $this->value($mask);
                foreach ($cur as $g => $x) {
                    $phi[$i][$g] += $x - $prev[$g];
                }
                $prev = $cur;
            }
        }
        foreach ($phi as $i => $row) {
            foreach ($row as $g => $x) {
                $phi[$i][$g] = $x / $count;
            }
        }
        return $phi;
    }

    /**
     * Monte Carlo Shapley (Castro, Gómez & Tejada 2009) with antithetic
     * (reversed) orderings, for games too big to enumerate.
     * @return array{0: list<list<float>>, 1: list<list<float>>} values and standard errors
     */
    public function sampled(Rng $rng, int $pairs): array
    {
        $n = $this->count();
        $sum = array_fill(0, $n, array_fill(0, $this->G, 0.0));
        $sq = $sum;
        $m = 0;
        for ($k = 0; $k < $pairs; ++$k) {
            $perm = range(0, $n - 1);
            for ($i = $n - 1; $i > 0; --$i) {
                $j = $rng->int(0, $i);
                [$perm[$i], $perm[$j]] = [$perm[$j], $perm[$i]];
            }
            $pair = array_fill(0, $n, array_fill(0, $this->G, 0.0));
            foreach ([$perm, array_reverse($perm)] as $order) {
                $mask = 0;
                $prev = $this->value(0);
                foreach ($order as $i) {
                    $mask |= 1 << $i;
                    $cur = $this->value($mask);
                    foreach ($cur as $g => $x) {
                        $pair[$i][$g] += 0.5 * ($x - $prev[$g]);
                    }
                    $prev = $cur;
                }
            }
            foreach ($pair as $i => $row) {
                foreach ($row as $g => $x) {
                    $sum[$i][$g] += $x;
                    $sq[$i][$g] += $x * $x;
                }
            }
            ++$m;
        }
        $mean = $se = [];
        foreach ($sum as $i => $row) {
            foreach ($row as $g => $x) {
                $mu = $x / $m;
                $var = $m > 1 ? max(0.0, ($sq[$i][$g] - $m * $mu * $mu) / ($m - 1)) : 0.0;
                $mean[$i][$g] = $mu;
                $se[$i][$g] = sqrt($var / $m);
            }
        }
        return [$mean, $se];
    }

    private static function popcount(int $x): int
    {
        $c = 0;
        while ($x) {
            $x &= $x - 1;
            ++$c;
        }
        return $c;
    }

    /**
     * @param list<int> $items
     * @return \Generator<list<int>>
     */
    private static function permutations(array $items): \Generator
    {
        if (count($items) <= 1) {
            yield $items;
            return;
        }
        foreach ($items as $i => $x) {
            $rest = $items;
            unset($rest[$i]);
            foreach (self::permutations(array_values($rest)) as $p) {
                yield array_merge([$x], $p);
            }
        }
    }

    /**
     * Stage-level Shapley values on every posterior draw: medians and 90% intervals.
     * @param list<array{rate: list<list<float>>, pass: list<list<list<float>>>}> $draws
     * @return array{lo: list<list<float>>, hi: list<list<float>>, median: list<list<float>>}
     */
    public static function intervals(Court $court, array $draws): array
    {
        $acc = [];
        foreach ($draws as $d) {
            $phi = (new self($court, $d))->exact();
            foreach ($phi as $i => $row) {
                foreach ($row as $g => $x) {
                    $acc[$i][$g][] = $x;
                }
            }
        }
        $lo = $hi = $med = [];
        foreach ($acc as $i => $row) {
            foreach ($row as $g => $xs) {
                $lo[$i][$g] = Mathx::quantile($xs, 0.05);
                $hi[$i][$g] = Mathx::quantile($xs, 0.95);
                $med[$i][$g] = Mathx::quantile($xs, 0.5);
            }
        }
        return ['lo' => $lo, 'hi' => $hi, 'median' => $med];
    }
}
