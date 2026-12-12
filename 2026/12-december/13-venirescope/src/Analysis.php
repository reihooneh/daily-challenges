<?php

declare(strict_types=1);

namespace Venirescope;

/** Runs the pieces once and keeps the results, so every report reads the same numbers. */
final class Analysis
{
    public readonly Funnel $fit;
    /** @var array{rate: list<list<float>>, pass: list<list<list<float>>>} */
    public readonly array $point;
    /** @var list<array{rate: list<list<float>>, pass: list<list<list<float>>>}> */
    public readonly array $draws;
    /** @var array<string, mixed> */
    private array $cache = [];

    public function __construct(public readonly Court $court, public readonly int $nDraws = 200, public readonly int $seed = 1)
    {
        $this->fit = Funnel::fit($court);
        $this->point = $this->fit->pointParams();
        $this->draws = $this->fit->draws(new Rng($seed), $nDraws);
    }

    /** @return list<array<string, float|int|string>> */
    public function classical(): array
    {
        return $this->cache['classical'] ??= Disparity::classical($this->court);
    }

    /** @return list<array<string, float|string>> */
    public function model(): array
    {
        return $this->cache['model'] ??= Disparity::model($this->court, $this->fit, $this->draws);
    }

    /** @return array{observed: list<list<float>>, model: list<list<float>>, lo: list<list<float>>, hi: list<list<float>>} */
    public function levels(): array
    {
        return $this->cache['levels'] ??= Disparity::byLevel($this->court, $this->fit, $this->draws);
    }

    /** @return list<array<string, mixed>> */
    public function panels(): array
    {
        return $this->cache['panels'] ??= Disparity::panels($this->court, $this->draws);
    }

    /**
     * Stage-level Shapley values at the posterior mode, with 90% intervals.
     * @return array{players: list<string>, phi: list<list<float>>, lo: list<list<float>>, hi: list<list<float>>}
     */
    public function shapley(): array
    {
        if (!isset($this->cache['shapley'])) {
            $sh = new Shapley($this->court, $this->point);
            $iv = Shapley::intervals($this->court, $this->draws);
            $this->cache['shapley'] = ['players' => $sh->players, 'phi' => $sh->exact(), 'lo' => $iv['lo'], 'hi' => $iv['hi']];
        }
        return $this->cache['shapley'];
    }

    /**
     * Group-versus-geography split of every stage (exact up to 14 players, else sampled).
     * @return array{players: list<string>, phi: list<list<float>>, se: list<list<float>>|null}
     */
    public function shapleySplit(): array
    {
        if (!isset($this->cache['split'])) {
            $sh = new Shapley($this->court, $this->point, true);
            if ($sh->count() <= Shapley::EXACT_LIMIT) {
                $this->cache['split'] = ['players' => $sh->players, 'phi' => $sh->exact(), 'se' => null];
            } else {
                [$phi, $se] = $sh->sampled(new Rng($this->seed + 7), 400);
                $this->cache['split'] = ['players' => $sh->players, 'phi' => $phi, 'se' => $se];
            }
        }
        return $this->cache['split'];
    }

    /**
     * The summons plan and its comparison with the status quo and a proportional plan.
     * @return array<string, mixed>
     */
    public function remedy(?float $budget = null, ?float $jurors = null, float $capFraction = 0.05, float $floorFraction = 0.5): array
    {
        $key = 'remedy|' . json_encode([$budget, $jurors, $capFraction, $floorFraction]);
        if (isset($this->cache[$key])) {
            return $this->cache[$key];
        }
        $now = Remedy::statusQuo($this->court);
        $budget ??= array_sum($now);
        $jurors ??= Remedy::currentYield($this->court);
        $cap = [];
        foreach ($this->court->pop as $a => $row) {
            $cap[] = max($now[$a], $capFraction * array_sum($row));
        }
        if (array_sum($cap) < $budget) {
            throw new InputError('the area caps allow only ' . (int) array_sum($cap) . ' summonses; raise --cap or lower --budget');
        }
        $prop = Remedy::proportional($this->court, $budget);
        $floor = [];
        foreach ($prop as $a => $v) {
            $floor[] = min($cap[$a], $floorFraction * $v);
        }
        $rm = new Remedy($this->court, $this->draws, $jurors, $budget, $cap, $floor);
        $cont = $rm->solveContinuous();
        $int = $rm->round($cont['x']);
        $sq = $now;
        if (array_sum($sq) > $budget) {
            $f = $budget / array_sum($sq);
            $sq = array_map(static fn (float $v): float => $v * $f, $sq);
        }
        $plans = [
            'status quo' => $sq,
            'proportional' => $prop,
            'optimised' => array_map('floatval', $int),
        ];
        $rows = [];
        foreach ($plans as $name => $x) {
            $o = $rm->outcome($x);
            $rows[$name] = ['x' => $x, 'loss' => $rm->loss($x), 'outcome' => $o, 'used' => array_sum($x)];
        }
        return $this->cache[$key] = [
            'budget' => $budget,
            'jurors' => $jurors,
            'cap' => $cap,
            'floor' => $floor,
            'continuous' => $cont,
            'plans' => $rows,
        ];
    }
}
