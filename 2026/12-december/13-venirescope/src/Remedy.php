<?php

declare(strict_types=1);

namespace Venirescope;

/**
 * Plans where a court should send its summonses, area by area, so the
 * jurors who actually turn up look like the community.
 *
 * Decision: x_a summonses per term to area a (floor_a ≤ x_a ≤ cap_a, Σ x_a ≤ B).
 * The floor keeps every area in the jury pool: nobody's chance of being
 * summoned falls below a set fraction of the proportional plan's.
 * Expected jurors of group g:  Y_g(x) = Σ_a x_a · u_{a,g},
 *   u_{a,g} = (share of area-a summonses reaching group g) × Π_s p_s(g, a).
 * Loss (sample-average approximation over posterior draws d):
 *   L(x) = (1/D) Σ_d Σ_g (Y^d_g(x) − π_g J)² / (π_g J),
 * a χ²-type distance from every group's fair quota of the J jurors needed.
 * L is a convex quadratic, minimised by FISTA with an exact projection onto
 * the capped simplex, then rounded to whole summonses and polished by
 * exchange moves. Only areas are targeted, never individuals by group.
 */
final class Remedy
{
    /** @var list<list<float>> half-Hessian Q (L = xᵀQx + cᵀx + J) */
    public array $Q = [];
    /** @var list<float> */
    public array $c = [];
    /** @var list<list<list<float>>> u[d][a][g] */
    public array $u = [];
    /** @var list<float> */
    public array $pi;
    /** @var list<float> */
    public array $floor;

    /**
     * @param list<array{rate: list<list<float>>, pass: list<list<list<float>>>}> $draws
     * @param list<float> $cap
     * @param list<float>|null $floor
     */
    public function __construct(private readonly Court $court, array $draws, public readonly float $jurors, public readonly float $budget, public readonly array $cap, ?array $floor = null)
    {
        $this->floor = $floor ?? array_fill(0, $court->areaCount(), 0.0);
        foreach ($this->floor as $a => $f) {
            if ($f < 0 || $f > $cap[$a]) {
                throw new \InvalidArgumentException('each area floor must lie between 0 and its cap');
            }
        }
        if (array_sum($this->floor) > $budget) {
            throw new \InvalidArgumentException('the area floors need more summonses than the budget');
        }
        if (!($jurors > 0) || !($budget > 0)) {
            throw new \InvalidArgumentException('jurors and budget must be positive');
        }
        $this->pi = $court->popShares();
        $A = $court->areaCount();
        $G = $court->groupCount();
        foreach ($draws as $d) {
            $ud = [];
            for ($a = 0; $a < $A; ++$a) {
                $reach = [];
                for ($g = 0; $g < $G; ++$g) {
                    $reach[$g] = $court->pop[$a][$g] * $d['rate'][$a][$g];
                }
                $rs = array_sum($reach);
                $row = [];
                for ($g = 0; $g < $G; ++$g) {
                    $v = $rs > 0 ? $reach[$g] / $rs : 0.0;
                    foreach ($d['pass'] as $stage) {
                        $v *= $stage[$a][$g];
                    }
                    $row[] = $v;
                }
                $ud[] = $row;
            }
            $this->u[] = $ud;
        }
        $D = count($this->u);
        $this->Q = array_fill(0, $A, array_fill(0, $A, 0.0));
        $this->c = array_fill(0, $A, 0.0);
        foreach ($this->u as $ud) {
            for ($g = 0; $g < $G; ++$g) {
                $w = 1.0 / ($this->pi[$g] * $jurors * $D);
                for ($a = 0; $a < $A; ++$a) {
                    $this->c[$a] -= 2.0 * $ud[$a][$g] / $D;
                    for ($b = 0; $b < $A; ++$b) {
                        $this->Q[$a][$b] += $w * $ud[$a][$g] * $ud[$b][$g];
                    }
                }
            }
        }
    }

    /** @param list<float> $x */
    public function loss(array $x): float
    {
        $qx = Linalg::matVec($this->Q, $x);
        $l = $this->jurors;
        foreach ($x as $a => $v) {
            $l += $v * $qx[$a] + $this->c[$a] * $v;
        }
        return $l;
    }

    /**
     * @param list<float> $x
     * @return list<float>
     */
    public function gradient(array $x): array
    {
        $qx = Linalg::matVec($this->Q, $x);
        $out = [];
        foreach ($qx as $a => $v) {
            $out[] = 2.0 * $v + $this->c[$a];
        }
        return $out;
    }

    /**
     * Euclidean projection onto {floor ≤ x ≤ cap, Σx ≤ B}: clip, and if the budget
     * binds find the shift τ with Σ clip(y − τ) = B by bisection.
     * @param list<float> $y
     * @return list<float>
     */
    public function project(array $y): array
    {
        $clip = function (float $t) use ($y): array {
            $out = [];
            foreach ($y as $a => $v) {
                $out[] = min($this->cap[$a], max($this->floor[$a], $v - $t));
            }
            return $out;
        };
        $x = $clip(0.0);
        if (array_sum($x) <= $this->budget) {
            return $x;
        }
        $lo = 0.0;
        $hi = max(1.0, max($y) - min($this->floor));
        for ($i = 0; $i < 100; ++$i) {
            $mid = 0.5 * ($lo + $hi);
            if (array_sum($clip($mid)) > $this->budget) {
                $lo = $mid;
            } else {
                $hi = $mid;
            }
        }
        return $clip($hi);
    }

    /**
     * FISTA (Beck & Teboulle 2009) with adaptive restart.
     * @return array{x: list<float>, loss: float, iterations: int, kkt: float}
     */
    public function solveContinuous(int $maxIter = 20000): array
    {
        $A = count($this->c);
        $L = max(1e-12, 2.0 * Linalg::maxEigen($this->Q));
        $x = $this->project(array_fill(0, $A, $this->budget / $A));
        $yv = $x;
        $t = 1.0;
        $f = $this->loss($x);
        $it = 0;
        for (; $it < $maxIter; ++$it) {
            $g = $this->gradient($yv);
            $step = [];
            foreach ($yv as $a => $v) {
                $step[] = $v - $g[$a] / $L;
            }
            $xn = $this->project($step);
            $fn = $this->loss($xn);
            if ($fn > $f) {
                // Restart momentum when the objective goes up (O'Donoghue & Candès 2015).
                $t = 1.0;
                $yv = $x;
                continue;
            }
            $tn = 0.5 * (1.0 + sqrt(1.0 + 4.0 * $t * $t));
            $yv = [];
            foreach ($xn as $a => $v) {
                $yv[] = $v + ($t - 1.0) / $tn * ($v - $x[$a]);
            }
            $x = $xn;
            $f = $fn;
            $t = $tn;
            if ($it % 25 === 0 && $this->kkt($x, $L) < 1e-7 * max(1.0, $this->budget)) {
                break;
            }
        }
        return ['x' => $x, 'loss' => $f, 'iterations' => $it, 'kkt' => $this->kkt($x, $L)];
    }

    /**
     * Size of the projected-gradient step: zero exactly at a KKT point.
     * @param list<float> $x
     */
    public function kkt(array $x, ?float $L = null): float
    {
        $L ??= max(1e-12, 2.0 * Linalg::maxEigen($this->Q));
        $g = $this->gradient($x);
        $step = [];
        foreach ($x as $a => $v) {
            $step[] = $v - $g[$a] / $L;
        }
        $p = $this->project($step);
        $s = 0.0;
        foreach ($x as $a => $v) {
            $s = max($s, abs($v - $p[$a]));
        }
        return $s;
    }

    /**
     * Whole summonses: largest-remainder rounding, then exchange moves (one
     * summons from area i to area j, or one added or removed) while any helps.
     * @param list<float> $x
     * @return list<int>
     */
    public function round(array $x): array
    {
        $A = count($x);
        $capI = array_map(static fn (float $c): int => (int) floor($c), $this->cap);
        $floorI = array_map(static fn (float $f): int => (int) ceil($f - 1e-9), $this->floor);
        $target = (int) min(floor($this->budget), round(array_sum($x)));
        $xi = [];
        $rem = [];
        foreach ($x as $a => $v) {
            $xi[$a] = max($floorI[$a], min($capI[$a], (int) floor($v)));
            $rem[$a] = $v - floor($v);
        }
        arsort($rem);
        foreach (array_keys($rem) as $a) {
            if (array_sum($xi) >= $target) {
                break;
            }
            if ($xi[$a] < $capI[$a]) {
                ++$xi[$a];
            }
        }
        $budget = (int) floor($this->budget);
        $xf = array_map('floatval', $xi);
        $g = $this->gradient($xf);
        for ($iter = 0; $iter < 100000; ++$iter) {
            $best = -1e-12;
            $move = null;
            for ($i = -1; $i < $A; ++$i) {
                for ($j = -1; $j < $A; ++$j) {
                    if ($i === $j) {
                        continue;
                    }
                    if ($i >= 0 && $xi[$i] <= $floorI[$i]) {
                        continue;
                    }
                    if ($j >= 0 && $xi[$j] >= $capI[$j]) {
                        continue;
                    }
                    $sum = array_sum($xi) + ($j >= 0 ? 1 : 0) - ($i >= 0 ? 1 : 0);
                    if ($sum > $budget) {
                        continue;
                    }
                    // ΔL for δ = e_j − e_i from the quadratic form.
                    $d = 0.0;
                    if ($j >= 0) {
                        $d += $g[$j] + $this->Q[$j][$j];
                    }
                    if ($i >= 0) {
                        $d += -$g[$i] + $this->Q[$i][$i];
                    }
                    if ($i >= 0 && $j >= 0) {
                        $d -= 2.0 * $this->Q[$i][$j];
                    }
                    if ($d < $best) {
                        $best = $d;
                        $move = [$i, $j];
                    }
                }
            }
            if ($move === null) {
                break;
            }
            [$i, $j] = $move;
            if ($i >= 0) {
                --$xi[$i];
            }
            if ($j >= 0) {
                ++$xi[$j];
            }
            for ($a = 0; $a < $A; ++$a) {
                $g[$a] += 2.0 * (($j >= 0 ? $this->Q[$a][$j] : 0.0) - ($i >= 0 ? $this->Q[$a][$i] : 0.0));
            }
        }
        return $xi;
    }

    /**
     * Every whole-number allocation, for checking on small cases.
     * @return array{0: list<int>, 1: float}
     */
    public function bruteForce(): array
    {
        $A = count($this->c);
        $capI = array_map(static fn (float $c): int => (int) floor($c), $this->cap);
        $floorI = array_map(static fn (float $f): int => (int) ceil($f - 1e-9), $this->floor);
        $budget = (int) floor($this->budget);
        $best = [array_fill(0, $A, 0), INF];
        $x = array_fill(0, $A, 0);
        $rec = function (int $a, int $left) use (&$rec, &$best, &$x, $A, $capI, $floorI): void {
            if ($a === $A) {
                $l = $this->loss(array_map('floatval', $x));
                if ($l < $best[1] - 1e-12) {
                    $best = [$x, $l];
                }
                return;
            }
            for ($v = $floorI[$a]; $v <= min($capI[$a], $left); ++$v) {
                $x[$a] = $v;
                $rec($a + 1, $left - $v);
            }
            $x[$a] = 0;
        };
        $rec(0, $budget);
        return $best;
    }

    /**
     * Expected jurors by group for an allocation, with 90% bands over draws.
     * @param list<float>|list<int> $x
     * @return array{mean: list<float>, share: list<float>, share_lo: list<float>, share_hi: list<float>, total: float}
     */
    public function outcome(array $x): array
    {
        $G = count($this->pi);
        $shares = array_fill(0, $G, []);
        $mean = array_fill(0, $G, 0.0);
        foreach ($this->u as $ud) {
            $y = array_fill(0, $G, 0.0);
            foreach ($x as $a => $v) {
                for ($g = 0; $g < $G; ++$g) {
                    $y[$g] += $v * $ud[$a][$g];
                }
            }
            $s = array_sum($y);
            foreach ($y as $g => $v) {
                $mean[$g] += $v / count($this->u);
                $shares[$g][] = $s > 0 ? $v / $s : 0.0;
            }
        }
        $tot = array_sum($mean);
        return [
            'mean' => $mean,
            'share' => array_map(static fn (float $v): float => $tot > 0 ? $v / $tot : 0.0, $mean),
            'share_lo' => array_map(static fn (array $xs): float => Mathx::quantile($xs, 0.05), $shares),
            'share_hi' => array_map(static fn (array $xs): float => Mathx::quantile($xs, 0.95), $shares),
            'total' => $tot,
        ];
    }

    /**
     * The court's current summonses per term in each area, and its budget.
     * @return list<float>
     */
    public static function statusQuo(Court $court): array
    {
        $T = max(1, count($court->terms));
        $x = array_fill(0, $court->areaCount(), 0.0);
        foreach ($court->records as $r) {
            $x[$r->area] += $r->counts[0] / $T;
        }
        return $x;
    }

    /** @return float average appearing jurors per term */
    public static function currentYield(Court $court): float
    {
        $S = $court->stageCount();
        $T = max(1, count($court->terms));
        $y = 0;
        foreach ($court->records as $r) {
            $y += $r->counts[$S];
        }
        return $y / $T;
    }

    /**
     * Summonses in proportion to eligible adults (the textbook "random" plan).
     * @return list<float>
     */
    public static function proportional(Court $court, float $budget): array
    {
        $sizes = array_map('array_sum', $court->pop);
        $tot = array_sum($sizes);
        return array_map(static fn (int $n): float => $budget * $n / $tot, $sizes);
    }
}
