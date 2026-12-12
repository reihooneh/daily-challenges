<?php

declare(strict_types=1);

namespace Venirescope;

/** The fitted model for one stage of the funnel. */
final class StageFit
{
    /**
     * @param list<float> $theta MAP of [μ, β_1..β_G, γ_1..γ_A]
     * @param list<list<float>> $covChol Cholesky factor of the Laplace covariance
     */
    public function __construct(
        public readonly array $theta,
        public readonly array $covChol,
        public readonly float $kappa,
        public readonly float $logLik,
        public readonly float $logLikBinomial,
        public readonly float $lrOverdispersion,
        public readonly float $pOverdispersion,
        public readonly int $nObs,
        public readonly bool $converged,
        public readonly float $designEffect = 1.0,
    ) {
    }

    public function isBinomial(): bool
    {
        return is_infinite($this->kappa);
    }
}

/**
 * The juror funnel as a statistical model.
 *
 * Summons: each group's summons rate per eligible adult in each area gets a
 * Jeffreys Gamma posterior (Poisson counts). Every later stage s is a
 * beta-binomial logistic model
 *     n_s ~ BetaBinomial(n_{s−1}, p, κ_s),  logit p = μ_s + β_{s,group} + γ_{s,area},
 * with Gaussian priors, fitted by damped Newton (MAP), its overdispersion κ_s
 * chosen by profile likelihood, and a Laplace approximation for uncertainty.
 *
 * A parameter set ("params") is array{rate: list<list<float>>, pass: list<list<list<float>>>}
 * with rate[area][group] and pass[stage][area][group].
 */
final class Funnel
{
    public const TAU_MU = 10.0;
    public const TAU_GROUP = 1.5;
    public const TAU_AREA = 1.5;
    public const KAPPA_MIN = 1.0;
    public const KAPPA_MAX = 1.0e6;

    /** @var list<StageFit> */
    public array $fits = [];
    /** @var list<list<float>> summons count per area/group (all terms) */
    public array $summoned = [];
    /** Pearson dispersion of the summonses' group mix across terms (≥ 1). */
    public float $summonsDispersion = 1.0;

    private function __construct(public readonly Court $court)
    {
    }

    public static function fit(Court $court): self
    {
        $f = new self($court);
        $A = $court->areaCount();
        $G = $court->groupCount();
        $f->summoned = array_fill(0, $A, array_fill(0, $G, 0.0));
        foreach ($court->records as $r) {
            $f->summoned[$r->area][$r->group] += $r->counts[0];
        }
        $f->summonsDispersion = self::summonsDispersion($court);
        for ($s = 1; $s <= $court->stageCount(); ++$s) {
            $f->fits[] = self::fitStage($court, $s);
        }
        return $f;
    }

    /**
     * With only C clusters a variance estimated from them is itself noisy;
     * scale it by (t_{C−1, 0.95} / z_{0.95})² so normal-theory intervals act
     * like t intervals with C − 1 degrees of freedom (Cameron & Miller 2015).
     */
    public static function smallClusterFactor(int $C): float
    {
        if ($C < 2) {
            return 1.0;
        }
        $t = Mathx::tQuantile(0.95, $C - 1);
        $z = 1.6448536269514722;
        return ($t / $z) ** 2;
    }

    /**
     * X²/df of the term × group table of summonses within each area, pooled:
     * how much more the mix moves from term to term than Poisson counts would.
     */
    public static function summonsDispersion(Court $court): float
    {
        $T = count($court->terms);
        $G = $court->groupCount();
        if ($T < 2) {
            return 1.0;
        }
        $x2 = 0.0;
        $df = 0;
        foreach ($court->areas as $a => $_) {
            $tab = array_fill(0, $T, array_fill(0, $G, 0));
            foreach ($court->records as $r) {
                if ($r->area === $a) {
                    $tab[$r->term][$r->group] += $r->counts[0];
                }
            }
            $rowT = array_map('array_sum', $tab);
            $colT = array_fill(0, $G, 0);
            foreach ($tab as $row) {
                foreach ($row as $g => $v) {
                    $colT[$g] += $v;
                }
            }
            $tot = array_sum($rowT);
            $rowsUsed = count(array_filter($rowT, static fn (int $v): bool => $v > 0));
            $colsUsed = count(array_filter($colT, static fn (int $v): bool => $v > 0));
            if ($tot <= 0 || $rowsUsed < 2 || $colsUsed < 2) {
                continue;
            }
            foreach ($tab as $t => $row) {
                foreach ($row as $g => $v) {
                    $e = $rowT[$t] * $colT[$g] / $tot;
                    if ($e > 0) {
                        $x2 += ($v - $e) ** 2 / $e;
                    }
                }
            }
            $df += ($rowsUsed - 1) * ($colsUsed - 1);
        }
        $perArea = $df > 0 ? $x2 / $df : 1.0;
        // The county-wide table catches shocks that hit every area at once.
        $tab = array_fill(0, $T, array_fill(0, $G, 0));
        foreach ($court->records as $r) {
            $tab[$r->term][$r->group] += $r->counts[0];
        }
        $rowT = array_map('array_sum', $tab);
        $colT = array_fill(0, $G, 0);
        foreach ($tab as $row) {
            foreach ($row as $g => $v) {
                $colT[$g] += $v;
            }
        }
        $tot = array_sum($rowT);
        $cx2 = 0.0;
        foreach ($tab as $t => $row) {
            foreach ($row as $g => $v) {
                $e = $tot > 0 ? $rowT[$t] * $colT[$g] / $tot : 0.0;
                if ($e > 0) {
                    $cx2 += ($v - $e) ** 2 / $e;
                }
            }
        }
        $county = $cx2 / (($T - 1) * ($G - 1));
        return max(1.0, max($perArea, $county) * self::smallClusterFactor($T));
    }

    /**
     * Observations for stage s: (n entering, y passing, group, area).
     * @return list<array{0:int,1:int,2:int,3:int,4:int}>
     */
    public static function observations(Court $court, int $s): array
    {
        $obs = [];
        foreach ($court->records as $r) {
            if ($r->counts[$s - 1] > 0) {
                $obs[] = [$r->counts[$s - 1], $r->counts[$s], $r->group, $r->area, $r->term];
            }
        }
        return $obs;
    }

    private static function fitStage(Court $court, int $s): StageFit
    {
        $G = $court->groupCount();
        $A = $court->areaCount();
        $obs = self::observations($court, $s);
        $dim = 1 + $G + $A;
        $theta = array_fill(0, $dim, 0.0);
        $nTot = 0;
        $yTot = 0;
        foreach ($obs as [$n, $y]) {
            $nTot += $n;
            $yTot += $y;
        }
        if ($nTot > 0) {
            $theta[0] = Mathx::logit(($yTot + 0.5) / ($nTot + 1.0));
        }
        // Binomial limit first: it is also the warm start for every κ.
        [$thBin, $fBin, $llBin, $okBin] = self::maximise($obs, $G, $theta, INF);
        // Coarse grid over log κ, then golden-section refinement around the best.
        $lo = log(self::KAPPA_MIN);
        $hi = log(self::KAPPA_MAX);
        $grid = [];
        $best = -1;
        $bestF = -INF;
        $warm = $thBin;
        for ($i = 0; $i <= 8; ++$i) {
            $u = $lo + ($hi - $lo) * $i / 8;
            [$th, $fv] = self::maximise($obs, $G, $warm, exp($u));
            $grid[$i] = [$u, $fv, $th];
            if ($fv > $bestF) {
                $bestF = $fv;
                $best = $i;
            }
        }
        $a = $grid[max(0, $best - 1)][0];
        $b = $grid[min(8, $best + 1)][0];
        $gr = (sqrt(5.0) - 1.0) / 2.0;
        $warm = $grid[$best][2];
        $x1 = $b - $gr * ($b - $a);
        $x2 = $a + $gr * ($b - $a);
        [$t1, $f1] = self::maximise($obs, $G, $warm, exp($x1));
        [$t2, $f2] = self::maximise($obs, $G, $warm, exp($x2));
        for ($it = 0; $it < 22; ++$it) {
            if ($f1 >= $f2) {
                $b = $x2;
                $x2 = $x1;
                $f2 = $f1;
                $t2 = $t1;
                $x1 = $b - $gr * ($b - $a);
                [$t1, $f1] = self::maximise($obs, $G, $t2, exp($x1));
            } else {
                $a = $x1;
                $x1 = $x2;
                $f1 = $f2;
                $t1 = $t2;
                $x2 = $a + $gr * ($b - $a);
                [$t2, $f2] = self::maximise($obs, $G, $t1, exp($x2));
            }
        }
        $u = $f1 >= $f2 ? $x1 : $x2;
        if ($grid[$best][1] > max($f1, $f2)) {
            $u = $grid[$best][0];
        }
        [$thBB, $fBB, $llBB, $okBB] = self::maximise($obs, $G, $grid[$best][2], exp($u));
        $lr = max(0.0, 2.0 * ($llBB - $llBin));
        // κ sits on the boundary of the binomial model: ½χ²₀ + ½χ²₁ (Self & Liang 1987).
        $pOver = 0.5 * Mathx::chi2Sf($lr, 1.0);
        $useBin = $fBin >= $fBB;
        $kappa = $useBin ? INF : exp($u);
        $thetaHat = $useBin ? $thBin : $thBB;
        [, , $M] = self::evaluate($obs, $G, $thetaHat, $kappa, true);
        $chol = Linalg::cholesky($M);
        $jitter = 1e-9;
        while ($chol === null && $jitter < 1e3) {
            for ($i = 0; $i < $dim; ++$i) {
                $M[$i][$i] += $jitter;
            }
            $chol = Linalg::cholesky($M);
            $jitter *= 10;
        }
        if ($chol === null) {
            throw new \RuntimeException('stage ' . $court->stages[$s - 1] . ': curvature is not positive definite');
        }
        $cov = Linalg::cholInverse($chol);
        $deff = self::designEffect($obs, $G, $thetaHat, $kappa, $cov, count($court->terms));
        if ($deff > 1.0) {
            foreach ($cov as $i => $row) {
                foreach ($row as $j => $v) {
                    $cov[$i][$j] = $v * $deff;
                }
            }
        }
        $covChol = Linalg::cholesky($cov) ?? array_fill(0, $dim, array_fill(0, $dim, 0.0));
        return new StageFit(
            $thetaHat,
            $covChol,
            $kappa,
            $useBin ? $llBin : $llBB,
            $llBin,
            $lr,
            $pOver,
            count($obs),
            $useBin ? $okBin : $okBB,
            $deff,
        );
    }

    /**
     * Cluster-robust check of the model's own error bars. Terms are clusters:
     * a bad term (a holiday mail-out, a court closure) moves every area at
     * once, which independent cell noise cannot explain. The sandwich
     * V = Σ B Σ with B = T/(T−1) Σ_t s_t s_tᵀ (Liang & Zeger 1986) is compared
     * with the Laplace covariance Σ, and the mean variance ratio over the
     * group and area effects (a Kish-style design effect, never below 1)
     * inflates Σ. With fewer than 4 terms there are too few clusters to say.
     * @param list<array{0:int,1:int,2:int,3:int,4:int}> $obs
     * @param list<float> $theta
     * @param list<list<float>> $cov
     */
    public static function designEffect(array $obs, int $G, array $theta, float $kappa, array $cov, int $T): float
    {
        if ($T < 4) {
            return 1.0;
        }
        $dim = count($theta);
        $scores = [];
        foreach ($obs as $o) {
            [, $grad] = self::evaluate([$o], $G, $theta, $kappa, true, false);
            $t = $o[4];
            $scores[$t] ??= array_fill(0, $dim, 0.0);
            foreach ($grad as $i => $v) {
                $scores[$t][$i] += $v;
            }
        }
        $C = count($scores);
        if ($C < 4) {
            return 1.0;
        }
        $B = array_fill(0, $dim, array_fill(0, $dim, 0.0));
        foreach ($scores as $st) {
            foreach ($st as $i => $a) {
                if ($a == 0.0) {
                    continue;
                }
                foreach ($st as $j => $b) {
                    $B[$i][$j] += $a * $b * $C / ($C - 1);
                }
            }
        }
        // Compare on what the shares depend on: each group's average linear
        // predictor over the areas, x_g = μ + β_g + mean_a γ_a. (Single
        // coefficients are no use: the prior alone pins down shifts between μ,
        // β and γ, and term shocks show up when areas are pooled.)
        $ratio = [];
        $A = $dim - 1 - $G;
        for ($g = 0; $g < $G; ++$g) {
            $x = array_fill(0, $dim, 0.0);
            $x[0] = 1.0;
            $x[1 + $g] = 1.0;
            for ($a = 0; $a < $A; ++$a) {
                $x[1 + $G + $a] = 1.0 / $A;
            }
            $sx = Linalg::matVec($cov, $x);
            $vm = 0.0;
            foreach ($x as $k => $v) {
                $vm += $v * $sx[$k];
            }
            $bs = Linalg::matVec($B, $sx);
            $vs = 0.0;
            foreach ($sx as $k => $v) {
                $vs += $v * $bs[$k];
            }
            if ($vm > 0) {
                $ratio[] = $vs / $vm;
            }
        }
        return max(1.0, Mathx::mean($ratio) * self::smallClusterFactor($C));
    }

    /**
     * Log posterior (up to a constant), its gradient and M = −Hessian.
     * @param list<array{0:int,1:int,2:int,3:int,4:int}> $obs
     * @param list<float> $theta
     * @return array{0:float,1:list<float>,2:list<list<float>>,3:float}
     */
    public static function evaluate(array $obs, int $G, array $theta, float $kappa, bool $derivs, bool $prior = true): array
    {
        $dim = count($theta);
        $ll = 0.0;
        $grad = $derivs ? array_fill(0, $dim, 0.0) : [];
        $M = $derivs ? array_fill(0, $dim, array_fill(0, $dim, 0.0)) : [];
        $binom = is_infinite($kappa);
        foreach ($obs as [$n, $y, $g, $a]) {
            $ig = 1 + $g;
            $ia = 1 + $G + $a;
            $p = Mathx::logistic($theta[0] + $theta[$ig] + $theta[$ia]);
            $p = min(1.0 - 1e-10, max(1e-10, $p));
            if ($binom) {
                $ll += $y * log($p) + ($n - $y) * log1p(-$p);
                if (!$derivs) {
                    continue;
                }
                $d1 = $y - $n * $p;
                $h = $n * $p * (1.0 - $p);
            } else {
                $al = $p * $kappa;
                $be = (1.0 - $p) * $kappa;
                $ll += Mathx::lgammaDiff($y, $al) + Mathx::lgammaDiff($n - $y, $be) - Mathx::lgammaDiff($n, $kappa);
                if (!$derivs) {
                    continue;
                }
                $lp = $kappa * (Mathx::digammaDiff($y, $al) - Mathx::digammaDiff($n - $y, $be));
                $lpp = -$kappa * $kappa * (Mathx::trigammaDiff($y, $al) + Mathx::trigammaDiff($n - $y, $be));
                $w = $p * (1.0 - $p);
                $d1 = $lp * $w;
                $h = -($lpp * $w * $w + $lp * $w * (1.0 - 2.0 * $p));
            }
            $grad[0] += $d1;
            $grad[$ig] += $d1;
            $grad[$ia] += $d1;
            foreach ([0, $ig, $ia] as $i) {
                foreach ([0, $ig, $ia] as $j) {
                    $M[$i][$j] += $h;
                }
            }
        }
        $lp = 0.0;
        for ($i = 0; $prior && $i < $dim; ++$i) {
            $tau = $i === 0 ? self::TAU_MU : ($i <= $G ? self::TAU_GROUP : self::TAU_AREA);
            $prec = 1.0 / ($tau * $tau);
            $lp -= 0.5 * $prec * $theta[$i] * $theta[$i];
            if ($derivs) {
                $grad[$i] -= $prec * $theta[$i];
                $M[$i][$i] += $prec;
            }
        }
        return [$ll + $lp, $grad, $M, $ll];
    }

    /**
     * Damped Newton ascent (Levenberg–Marquardt damping, backtracking line search).
     * @param list<array{0:int,1:int,2:int,3:int,4:int}> $obs
     * @param list<float> $theta
     * @return array{0:list<float>,1:float,2:float,3:bool}
     */
    public static function maximise(array $obs, int $G, array $theta, float $kappa): array
    {
        $dim = count($theta);
        [$f, $grad, $M, $ll] = self::evaluate($obs, $G, $theta, $kappa, true);
        $lambda = 0.0;
        for ($it = 0; $it < 200; ++$it) {
            $gmax = max(array_map('abs', $grad));
            if ($gmax < 1e-8 * max(1.0, abs($f) * 1e-3)) {
                return [$theta, $f, $ll, true];
            }
            $improved = false;
            for ($tries = 0; $tries < 12 && !$improved; ++$tries) {
                $Md = $M;
                for ($i = 0; $i < $dim; ++$i) {
                    $Md[$i][$i] += $lambda * max(1e-8, $M[$i][$i]);
                }
                $L = Linalg::cholesky($Md);
                if ($L === null) {
                    $lambda = $lambda > 0 ? $lambda * 10 : 1e-3;
                    continue;
                }
                $step = Linalg::cholSolve($L, $grad);
                $t = 1.0;
                for ($bt = 0; $bt < 30; ++$bt) {
                    $cand = [];
                    for ($i = 0; $i < $dim; ++$i) {
                        $cand[$i] = $theta[$i] + $t * $step[$i];
                    }
                    [$fc] = self::evaluate($obs, $G, $cand, $kappa, false);
                    if ($fc >= $f - 1e-12 * abs($f)) {
                        $gain = $fc - $f;
                        $theta = $cand;
                        [$f, $grad, $M, $ll] = self::evaluate($obs, $G, $theta, $kappa, true);
                        $improved = true;
                        $lambda = $lambda > 1e-6 ? $lambda / 10 : 0.0;
                        if ($gain <= 1e-13 * max(1.0, abs($f)) && max(array_map('abs', $step)) * $t < 1e-9) {
                            return [$theta, $f, $ll, true];
                        }
                        break;
                    }
                    $t *= 0.5;
                }
                if (!$improved) {
                    $lambda = $lambda > 0 ? $lambda * 10 : 1e-3;
                }
            }
            if (!$improved) {
                return [$theta, $f, $ll, $gmax < 1e-4];
            }
        }
        return [$theta, $f, $ll, false];
    }

    /** @return array{rate: list<list<float>>, pass: list<list<list<float>>>} */
    public function pointParams(): array
    {
        $rate = $this->rates(null);
        $pass = [];
        foreach ($this->fits as $fit) {
            $pass[] = $this->passFromTheta($fit->theta);
        }
        return ['rate' => $rate, 'pass' => $pass];
    }

    /** @return list<array{rate: list<list<float>>, pass: list<list<list<float>>>}> */
    public function draws(Rng $rng, int $n): array
    {
        $out = [];
        for ($d = 0; $d < $n; ++$d) {
            $pass = [];
            foreach ($this->fits as $fit) {
                $dim = count($fit->theta);
                $z = [];
                for ($i = 0; $i < $dim; ++$i) {
                    $z[] = $rng->normal();
                }
                $th = $fit->theta;
                for ($i = 0; $i < $dim; ++$i) {
                    for ($k = 0; $k <= $i; ++$k) {
                        $th[$i] += $fit->covChol[$i][$k] * $z[$k];
                    }
                }
                $pass[] = $this->passFromTheta($th);
            }
            $out[] = ['rate' => $this->rates($rng), 'pass' => $pass];
        }
        return $out;
    }

    /**
     * @param list<float> $theta
     * @return list<list<float>>
     */
    private function passFromTheta(array $theta): array
    {
        $G = $this->court->groupCount();
        $out = [];
        foreach ($this->court->areas as $a => $_) {
            $row = [];
            for ($g = 0; $g < $G; ++$g) {
                $row[] = Mathx::logistic($theta[0] + $theta[1 + $g] + $theta[1 + $G + $a]);
            }
            $out[] = $row;
        }
        return $out;
    }

    /**
     * Summons rate per eligible adult per term: Jeffreys Gamma(S + ½, N·T) posterior.
     * @return list<list<float>>
     */
    private function rates(?Rng $rng): array
    {
        $T = max(1, count($this->court->terms));
        $out = [];
        foreach ($this->court->pop as $a => $row) {
            $r = [];
            foreach ($row as $g => $n) {
                if ($n <= 0) {
                    $r[] = 0.0;
                    continue;
                }
                // Jeffreys Gamma(S + ½, N·T), widened by the term-to-term dispersion φ
                // (same mean, φ times the variance).
                $shape = ($this->summoned[$a][$g] + 0.5) / $this->summonsDispersion;
                $r[] = ($rng === null ? $shape : $rng->gamma($shape)) * $this->summonsDispersion / ($n * $T);
            }
            $out[] = $r;
        }
        return $out;
    }

    /**
     * Expected share of each group among the people who get through the first
     * $levels stages (level 0 = among those summoned).
     * @param array{rate: list<list<float>>, pass: list<list<list<float>>>} $params
     * @return list<float>
     */
    public static function shares(Court $court, array $params, ?int $levels = null): array
    {
        $levels ??= count($params['pass']);
        $G = $court->groupCount();
        $y = array_fill(0, $G, 0.0);
        foreach ($court->pop as $a => $row) {
            foreach ($row as $g => $n) {
                $v = $n * $params['rate'][$a][$g];
                for ($s = 0; $s < $levels; ++$s) {
                    $v *= $params['pass'][$s][$a][$g];
                }
                $y[$g] += $v;
            }
        }
        $sum = array_sum($y);
        return array_map(static fn (float $v): float => $sum > 0 ? $v / $sum : 0.0, $y);
    }
}
