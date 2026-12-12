<?php

declare(strict_types=1);

// Tests for Venirescope: php tests/run.php
require __DIR__ . '/../src/autoload.php';

// Any warning, notice or deprecation fails the run.
set_error_handler(static function (int $no, string $msg, string $file, int $line): bool {
    throw new ErrorException($msg, 0, $no, $file, $line);
});

use Venirescope\Analysis;
use Venirescope\Cli;
use Venirescope\Court;
use Venirescope\Disparity;
use Venirescope\Funnel;
use Venirescope\HtmlReport;
use Venirescope\InputError;
use Venirescope\Linalg;
use Venirescope\Mathx;
use Venirescope\Remedy;
use Venirescope\Rng;
use Venirescope\Shapley;
use Venirescope\Simulator;

$checks = 0;
$failed = 0;
function check(bool $ok, string $what): void
{
    global $checks, $failed;
    ++$checks;
    if (!$ok) {
        ++$failed;
        echo "  FAIL: $what\n";
    }
}
function near(float $a, float $b, float $tol, string $what): void
{
    check(abs($a - $b) <= $tol, sprintf('%s (got %.12g, want %.12g)', $what, $a, $b));
}
function section(string $name): void
{
    echo "$name\n";
}
function parseError(string $text): string
{
    try {
        Court::parse($text);
        return '';
    } catch (InputError $e) {
        return $e->getMessage();
    }
}
/**
 * @param list<string> $args
 * @return array{0:int,1:string,2:string}
 */
function cli(array $args, string $stdin = ''): array
{
    $in = fopen('php://memory', 'w+');
    fwrite($in, $stdin);
    rewind($in);
    $out = fopen('php://memory', 'w+');
    $err = fopen('php://memory', 'w+');
    $code = Cli::run($args, $in, $out, $err);
    rewind($out);
    rewind($err);
    return [$code, (string) stream_get_contents($out), (string) stream_get_contents($err)];
}

$tmp = sys_get_temp_dir() . '/venirescope-tests-' . getmypid();
@mkdir($tmp, 0700);
register_shutdown_function(static function () use ($tmp): void {
    foreach (glob("$tmp/{,.}*", GLOB_BRACE) ?: [] as $f) {
        if (is_link($f) || is_file($f)) {
            unlink($f);
        }
    }
    foreach (glob("$tmp/*") ?: [] as $d) {
        if (is_dir($d)) {
            rmdir($d);
        }
    }
    @rmdir($tmp);
});

$small = <<<'TXT'
court Small Test Court
groups A B
stages delivered appeared
venire 20
jury 6
area North 1000 3000
area South 2000 1000
record T1 North A 50 45 30
record T1 North B 150 140 120
record T1 South A 100 80 50
record T1 South B 50 48 40
record T2 North A 55 50 31
record T2 North B 140 130 115
record T2 South A 90 75 52
record T2 South B 60 55 47
TXT;

// ---------------------------------------------------------------- special functions
section('special functions against closed forms');
$lf = 0.0;
for ($n = 1; $n <= 60; ++$n) {
    $lf += log($n);
    near(Mathx::lgamma($n + 1.0), $lf, 1e-10 * max(1.0, $lf), "lgamma($n+1) = ln $n!");
}
near(Mathx::lgamma(0.5), 0.5 * log(M_PI), 1e-13, 'lgamma(1/2) = ln √π');
near(Mathx::lgamma(0.1), 2.252712651734206, 1e-12, 'lgamma(0.1) by reflection');
$euler = 0.5772156649015329;
near(Mathx::digamma(1.0), -$euler, 1e-13, 'ψ(1) = −γ');
near(Mathx::digamma(0.5), -$euler - 2 * log(2.0), 1e-13, 'ψ(1/2) = −γ − 2 ln 2');
near(Mathx::trigamma(1.0), M_PI ** 2 / 6, 1e-12, 'ψ₁(1) = π²/6');
near(Mathx::trigamma(0.5), M_PI ** 2 / 2, 1e-12, 'ψ₁(1/2) = π²/2');
foreach ([[30, 0.7], [200, 3.3], [1000, 45.0], [5000, 0.02]] as [$m, $c]) {
    $d1 = $d2 = $lg = 0.0;
    for ($k = 0; $k < $m; ++$k) {
        $d1 += 1 / ($c + $k);
        $d2 += 1 / (($c + $k) ** 2);
        $lg += log($c + $k);
    }
    near(Mathx::digammaDiff($m, $c), $d1, 1e-10 * max(1, $d1), "ψ(c+m)−ψ(c) asymptotic path m=$m");
    near(Mathx::trigammaDiff($m, $c), $d2, 1e-10 * max(1, $d2), "ψ₁ difference m=$m");
    near(Mathx::lgammaDiff($m, $c), $lg, 1e-11 * abs($lg), "lnΓ difference m=$m");
}
near(Mathx::normCdf(1.959963984540054), 0.975, 1e-14, 'Φ(1.96) = 0.975');
near(Mathx::normCdf(-8.0), 6.22096057427178e-16, 1e-25, 'Φ(−8) far tail');
foreach ([1e-10, 0.001, 0.02425, 0.3, 0.5, 0.9, 0.999999] as $p) {
    near(Mathx::normCdf(Mathx::normQuantile($p)), $p, 1e-12 * max(1e-3, $p) + 1e-15, "Φ(Φ⁻¹($p))");
}
near(Mathx::chi2Sf(3.841458820694124, 1), 0.05, 1e-12, 'χ²₁ 95% point');
near(Mathx::chi2Sf(18.307038053275146, 10), 0.05, 1e-12, 'χ²₁₀ 95% point');
near(Mathx::gammaP(1.0, 2.5), 1 - exp(-2.5), 1e-14, 'P(1, x) = 1 − e^{−x}');
near(Mathx::tQuantile(0.975, 10), 2.228138851986274, 1e-9, 't₁₀ 97.5% point');
near(Mathx::tQuantile(0.95, 1), 6.313751514675043, 1e-8, 't₁ (Cauchy) 95% point = tan(0.45π)');
near(Mathx::betaInc(0.3, 2.0, 3.0), 0.3483, 1e-12, 'I_0.3(2,3) closed form');
foreach ([[30, 0.2], [100, 0.55], [7, 0.9]] as [$n, $p]) {
    $pmf = Mathx::binomPmf($n, $p);
    near(array_sum($pmf), 1.0, 1e-12, "binomial pmf n=$n sums to 1");
    $acc = 0.0;
    $worst = 0.0;
    foreach ($pmf as $k => $v) {
        $acc += $v;
        $worst = max($worst, abs(Mathx::binomCdf($k, $n, $p) - $acc));
    }
    check($worst < 1e-12, "binomial CDF by incomplete beta = summed pmf (n=$n, worst $worst)");
}
$q = Mathx::quantile([3.0, 1.0, 2.0, 4.0], 0.5);
near($q, 2.5, 1e-15, 'type-7 median');

// ---------------------------------------------------------------- linear algebra
section('linear algebra');
$rng = new Rng(3);
$B = [];
for ($i = 0; $i < 6; ++$i) {
    for ($j = 0; $j < 6; ++$j) {
        $B[$i][$j] = $rng->normal();
    }
}
$A = [];
for ($i = 0; $i < 6; ++$i) {
    for ($j = 0; $j < 6; ++$j) {
        $s = $i === $j ? 1.0 : 0.0;
        for ($k = 0; $k < 6; ++$k) {
            $s += $B[$i][$k] * $B[$j][$k];
        }
        $A[$i][$j] = $s;
    }
}
$L = Linalg::cholesky($A);
check($L !== null, 'Cholesky of an SPD matrix');
$b = [1.0, -2.0, 0.5, 3.0, 0.0, 1.5];
$x = Linalg::cholSolve($L, $b);
$r = Linalg::matVec($A, $x);
check(max(array_map(static fn ($u, $v) => abs($u - $v), $r, $b)) < 1e-10, 'Cholesky solve residual');
$inv = Linalg::cholInverse($L);
$worst = 0.0;
for ($i = 0; $i < 6; ++$i) {
    $row = Linalg::matVec($A, array_column($inv, $i));
    foreach ($row as $j => $v) {
        $worst = max($worst, abs($v - ($i === $j ? 1.0 : 0.0)));
    }
}
check($worst < 1e-9, 'A · A⁻¹ = I');
check(Linalg::cholesky([[1.0, 2.0], [2.0, 1.0]]) === null, 'Cholesky refuses an indefinite matrix');
near(Linalg::maxEigen([[2.0, 1.0], [1.0, 2.0]]), 3.0, 1e-9, 'power iteration: largest eigenvalue');

// ---------------------------------------------------------------- random numbers
section('random numbers');
$r1 = new Rng(99);
$r2 = new Rng(99);
check($r1->normal() === $r2->normal() && $r1->binomial(500, 0.3) === $r2->binomial(500, 0.3), 'same seed, same stream');
$rng = new Rng(5);
$xs = [];
for ($i = 0; $i < 20000; ++$i) {
    $xs[] = $rng->binomial(400, 0.3);
}
$m = Mathx::mean($xs);
$v = Mathx::mean(array_map(static fn ($x) => ($x - $m) ** 2, $xs));
near($m, 120.0, 0.25, 'binomial(400, 0.3) mean');
near($v, 84.0, 3.0, 'binomial(400, 0.3) variance');
$gs = [];
for ($i = 0; $i < 20000; ++$i) {
    $gs[] = $rng->gamma(0.4);
}
near(Mathx::mean($gs), 0.4, 0.02, 'gamma(0.4) mean (shape < 1 boost)');
$bs = [];
for ($i = 0; $i < 20000; ++$i) {
    $bs[] = $rng->beta(2.0, 6.0);
}
near(Mathx::mean($bs), 0.25, 0.005, 'beta(2, 6) mean');

// ---------------------------------------------------------------- parser and hostile input
section('parser: valid input');
$c = Court::parse($small);
check($c->groups === ['A', 'B'] && $c->stages === ['delivered', 'appeared'], 'groups and stages');
check(count($c->records) === 8 && count($c->terms) === 2, 'records and terms');
near(array_sum($c->popShares()), 1.0, 1e-15, 'population shares sum to 1');
$again = Court::parse($c->toText());
check($again->toText() === $c->toText(), 'round trip through toText');
check(Court::parse(str_replace("\n", "\r\n", $small))->toText() === $c->toText(), 'Windows line endings');
check(Court::parse("# comment\n" . str_replace('record T1', "record T1 ", $small) . "\n# end")->toText() === $c->toText(), 'comments and spacing');

section('parser: hostile and broken input');
$bad = [
    'empty input' => ['', 'no groups'],
    'NUL byte' => ["court x\0y\n", 'NUL'],
    'invalid UTF-8' => ["court \xff\xfe\n", 'UTF-8'],
    'very long line' => ['court ' . str_repeat('x', 5000), 'longer'],
    'unknown keyword' => ["grups A B\n", 'unknown keyword'],
    'one group only' => ["groups A\n", '2 to 8'],
    'nine groups' => ["groups A B C D E F G H I\n", '2 to 8'],
    'duplicate group' => ["groups A A\n", 'different'],
    'script tag label' => ["groups <script> B\n", 'bad name'],
    'area before groups' => ["area X 1 2\n", 'groups must come before'],
    'negative number' => ["groups A B\narea X -5 3\n", 'not a whole number'],
    'decimal number' => ["groups A B\narea X 1.5 3\n", 'not a whole number'],
    'exponent' => ["groups A B\narea X 1e9 3\n", 'not a whole number'],
    'huge number' => ["groups A B\narea X 999999999 3\n", 'above the limit'],
    'too many digits' => ["groups A B\narea X 99999999999 3\n", 'not a whole number'],
    'wrong field count' => ["groups A B\narea X 1\n", 'one number per group'],
    'record before stages' => ["groups A B\narea X 1 2\nrecord T X A 1 1\n", 'must come before'],
    'counts grow' => ["groups A B\nstages d a\narea X 10 10\nrecord T X A 5 6 1\n", 'must not grow'],
    'undeclared area' => ["groups A B\nstages d\narea X 10 10\nrecord T Y A 5 4\n", 'undeclared area'],
    'unknown group' => ["groups A B\nstages d\narea X 10 10\nrecord T X C 5 4\n", 'unknown group'],
    'duplicate record' => ["groups A B\nstages d\narea X 10 10\nrecord T X A 5 4\nrecord T X A 5 4\n", 'duplicate record'],
    'bad term label' => ["groups A B\nstages d\narea X 10 10\nrecord ../x X A 5 4\n", 'bad term'],
    'control character' => ["court a\x07b\n", 'control characters'],
    'jury larger than venire' => [str_replace('jury 6', 'jury 30', $small), 'jury is larger'],
    'group with no people' => ["groups A B\nstages d\narea X 10 0\nrecord T X A 5 4\n", 'no eligible population'],
    'summoned from nobody' => ["groups A B\nstages d\narea X 10 0\narea Y 0 10\nrecord T X B 5 4\nrecord T X A 5 4\n", 'where the population says there are none'],
    'nobody at the end' => ["groups A B\nstages d\narea X 10 10\nrecord T X A 5 0\n", 'nobody reached'],
    'venire out of range' => ["venire 0\n", 'at least 1'],
    'no records' => ["groups A B\nstages d\narea X 10 10\n", 'no records'],
];
foreach ($bad as $what => [$text, $needle]) {
    $msg = parseError($text);
    check($msg !== '' && str_contains($msg, $needle), "$what is refused ('$needle'; got '$msg')");
}
check(str_contains(parseError("groups A B\n\nfoo\n"), 'line 3'), 'errors give the line number');
check(!str_contains(parseError("groups A B\nwhat\x1b[31m\n"), "\x1b"), 'error messages never echo control bytes');
check(str_contains(parseError(str_repeat("# x\n", 50001)), 'too many lines'), 'line count cap');
check(str_contains(parseError(str_repeat('#', Court::MAX_BYTES + 1)), 'larger than'), 'byte cap');

section('parser: fuzzing (mutated valid files never crash)');
$frng = new Rng(2026);
$crashes = 0;
$alphabet = " \n\t0123456789-.#abcXYZ\0\xff<>/\\'\"";
for ($i = 0; $i < 400; ++$i) {
    $t = $small;
    $edits = $frng->int(1, 6);
    for ($e = 0; $e < $edits; ++$e) {
        $pos = $frng->int(0, max(0, strlen($t) - 1));
        switch ($frng->int(0, 3)) {
            case 0:
                $t = substr($t, 0, $pos) . substr($t, $pos + 1);
                break;
            case 1:
                $t = substr($t, 0, $pos) . $alphabet[$frng->int(0, strlen($alphabet) - 1)] . substr($t, $pos);
                break;
            case 2:
                $t = substr($t, 0, $pos) . substr($t, $pos, $frng->int(1, 40)) . substr($t, $pos);
                break;
            default:
                $t = substr($t, 0, $pos) . str_repeat('9', $frng->int(1, 12)) . substr($t, $pos);
        }
    }
    try {
        $court = Court::parse($t);
        Funnel::shares($court, Funnel::fit($court)->pointParams());
    } catch (InputError) {
    } catch (\Throwable $e) {
        ++$crashes;
        echo '    crash: ' . get_class($e) . ': ' . $e->getMessage() . "\n";
    }
}
check($crashes === 0, "400 mutated files: every one parsed and fitted or was refused cleanly ($crashes crashes)");

// ---------------------------------------------------------------- model
section('funnel model: derivatives and limits');
$obs = Funnel::observations($c, 1);
$G = $c->groupCount();
$theta = [0.8, 0.2, -0.3, 0.1, -0.15];
foreach ([INF, 35.0] as $kappa) {
    [$f0, $grad, $M] = Funnel::evaluate($obs, $G, $theta, $kappa, true);
    $h = 1e-6;
    $worstG = $worstH = 0.0;
    for ($i = 0; $i < count($theta); ++$i) {
        $tp = $theta;
        $tm = $theta;
        $tp[$i] += $h;
        $tm[$i] -= $h;
        [$fp, $gp] = Funnel::evaluate($obs, $G, $tp, $kappa, true);
        [$fm, $gm] = Funnel::evaluate($obs, $G, $tm, $kappa, true);
        $worstG = max($worstG, abs(($fp - $fm) / (2 * $h) - $grad[$i]) / max(1.0, abs($grad[$i])));
        for ($j = 0; $j < count($theta); ++$j) {
            $fd = -($gp[$j] - $gm[$j]) / (2 * $h);
            $worstH = max($worstH, abs($fd - $M[$i][$j]) / max(1.0, abs($M[$i][$j])));
        }
    }
    $k = is_infinite($kappa) ? 'binomial' : "κ=$kappa";
    check($worstG < 1e-6, "gradient matches finite differences ($k, $worstG)");
    check($worstH < 1e-5, "Hessian matches finite differences ($k, $worstH)");
}
[, , , $llBin] = Funnel::evaluate($obs, $G, $theta, INF, false);
[, , , $llBig] = Funnel::evaluate($obs, $G, $theta, 1e9, false);
near($llBig, $llBin, 1e-3, 'beta-binomial tends to the binomial as κ → ∞');
// One cell, flat-ish data: the MAP pass rate is the observed proportion.
$one = Court::parse("groups A B\nstages d\narea X 100 100\nrecord T X A 1000 700\nrecord T X B 1000 400\n");
$fit = Funnel::fit($one);
$pp = $fit->pointParams()['pass'][0][0];
near($pp[0], 0.7, 2e-3, 'MAP pass rate ≈ observed 700/1000');
near($pp[1], 0.4, 2e-3, 'MAP pass rate ≈ observed 400/1000');
check($fit->fits[0]->converged, 'Newton converged');

section('funnel model: recovering a known truth');
$sim = Simulator::make('riverbend', 2026);
$an = new Analysis($sim['court'], 200, 4);
$pi = $sim['court']->popShares();
$qTrue = Funnel::shares($sim['court'], $sim['truth']);
$inside = 0;
foreach ($an->model() as $g => $mrow) {
    $t = $qTrue[$g] / $pi[$g];
    $inside += ($t >= $mrow['rr_lo'] && $t <= $mrow['rr_hi']) ? 1 : 0;
}
check($inside >= 4, "riverbend: true ratio inside the 90% interval for $inside of 5 groups");
check($an->model()[0]['rr_hi'] < 1.0 && $an->model()[1]['rr_hi'] < 1.0, 'riverbend: the two groups built to lose out are flagged');
foreach ($an->fit->fits as $f) {
    check($f->converged && $f->designEffect >= 1.0, 'every stage converged with design effect ≥ 1');
}
$all = Funnel::shares($sim['court'], $an->point);
near(array_sum($all), 1.0, 1e-12, 'model shares sum to 1');
$lv = $an->levels();
check(count($lv['observed']) === 6 && abs(array_sum($lv['observed'][5]) - 1.0) < 1e-12, 'shares at every level');

// ---------------------------------------------------------------- Shapley
section('Shapley decomposition');
$sh = new Shapley($sim['court'], $an->point);
$ex = $sh->exact();
$bf = $sh->bruteForce();
$worst = 0.0;
foreach ($ex as $i => $row) {
    foreach ($row as $g => $vv) {
        $worst = max($worst, abs($vv - $bf[$i][$g]));
    }
}
check($worst < 1e-10, "exact (Gray-code subsets) = average over all 720 orderings ($worst)");
foreach ($sim['court']->groups as $g => $name) {
    $sum = array_sum(array_column($ex, $g));
    near($sum, log($all[$g] / $pi[$g]), 1e-10, "efficiency: $name's stage shares add up to ln RR");
}
$split = new Shapley($sim['court'], $an->point, true);
$exs = $split->exact();
foreach ($sim['court']->groups as $g => $name) {
    near(array_sum(array_column($exs, $g)), log($all[$g] / $pi[$g]), 1e-9, "split mode adds up too ($name)");
}
[$mc, $se] = $split->sampled(new Rng(8), 300);
$z = 0.0;
foreach ($exs as $i => $row) {
    foreach ($row as $g => $vv) {
        $z = max($z, abs($mc[$i][$g] - $vv) / max(1e-6, $se[$i][$g]));
    }
}
check($z < 5.0, "sampled Shapley within 5 standard errors of exact (worst $z)");
// A stage that treats everyone alike is a null player.
$flat = $an->point;
foreach ($flat['pass'][2] as $a => $row) {
    foreach ($row as $g => $_) {
        $flat['pass'][2][$a][$g] = 0.83;
    }
}
$phiFlat = (new Shapley($sim['court'], $flat))->exact();
check(max(array_map('abs', $phiFlat[3])) < 1e-12, 'null player: a stage equal for everyone gets zero');
$fair = Simulator::make('fair', 5);
$phiFair = (new Shapley($fair['court'], $fair['truth']))->exact();
$mx = 0.0;
foreach ($phiFair as $row) {
    $mx = max($mx, max(array_map('abs', $row)));
}
check($mx < 1e-12, 'a fair truth has nothing to share out');
// Small game: split mode with two stages brute-forced too (6 players).
$tiny = Court::parse($small);
$tf = Funnel::fit($tiny);
$ts = new Shapley($tiny, $tf->pointParams(), true);
$a1 = $ts->exact();
$a2 = $ts->bruteForce();
$w = 0.0;
foreach ($a1 as $i => $row) {
    foreach ($row as $g => $vv) {
        $w = max($w, abs($vv - $a2[$i][$g]));
    }
}
check($w < 1e-12, 'split game on a tiny court: exact = brute force');

// ---------------------------------------------------------------- remedy
section('summons plan optimiser');
$rm = new Remedy($tiny, $tf->draws(new Rng(2), 30), 60.0, 40.0, [30.0, 30.0], [5.0, 3.0]);
$xr = [12.0, 9.0];
$g0 = $rm->gradient($xr);
for ($i = 0; $i < 2; ++$i) {
    $e = $xr;
    $e[$i] += 1e-4;
    $f = $xr;
    $f[$i] -= 1e-4;
    near(($rm->loss($e) - $rm->loss($f)) / 2e-4, $g0[$i], 1e-6 * max(1.0, abs($g0[$i])), "loss gradient, area $i");
}
$sol = $rm->solveContinuous();
check($sol['kkt'] < 1e-4, 'continuous optimum satisfies KKT');
$prng = new Rng(4);
$beaten = 0;
for ($i = 0; $i < 2000; ++$i) {
    $y = $rm->project([60 * $prng->uniform(), 60 * $prng->uniform()]);
    if ($rm->loss($y) < $sol['loss'] - 1e-9) {
        ++$beaten;
    }
}
check($beaten === 0, 'no random feasible plan beats the continuous optimum');
$p = $rm->project([100.0, -5.0]);
check($p[0] <= 30.0 + 1e-9 && $p[1] >= 3.0 - 1e-9 && array_sum($p) <= 40.0 + 1e-6, 'projection is feasible');
$int = $rm->round($sol['x']);
[$bxi, $bl] = $rm->bruteForce();
$il = $rm->loss(array_map('floatval', $int));
check($il <= $bl + 1e-9, sprintf('rounded plan matches the brute-force best whole-number plan (%.6f vs %.6f)', $il, $bl));
check($int[0] >= 5 && $int[1] >= 3 && array_sum($int) <= 40, 'rounded plan respects floors and budget');
// Bigger brute-force comparison: three areas from a simulated court.
$s3 = Simulator::make('random', 31, 3, 3, 3, 6, 300);
$f3 = Funnel::fit($s3['court']);
$rm3 = new Remedy($s3['court'], $f3->draws(new Rng(1), 40), 30.0, 70.0, [45.0, 45.0, 45.0], [4.0, 4.0, 4.0]);
$i3 = $rm3->round($rm3->solveContinuous()['x']);
[, $bl3] = $rm3->bruteForce();
$gap = $rm3->loss(array_map('floatval', $i3)) - $bl3;
check($gap <= 0.01 * max(1.0, $bl3), sprintf('3-area plan within 1%% of brute force (gap %.2e)', $gap));
$rem = $an->remedy();
check($rem['plans']['optimised']['loss'] < $rem['plans']['status quo']['loss'], 'riverbend: plan beats the status quo on the posterior');
foreach ($rem['plans']['optimised']['x'] as $a => $xv) {
    check($xv >= $rem['floor'][$a] - 1e-9 && $xv <= $rem['cap'][$a] + 1e-9, 'riverbend plan inside floor and cap for area ' . $a);
}

// ---------------------------------------------------------------- disparity
section('disparity measures');
$cls = Disparity::classical($tiny);
$tot = $tiny->levelTotals()[2];
$o = $tot[0] / array_sum($tot);
$pA = $tiny->popShares()[0];
near($cls[0]['juror_share'], $o, 1e-15, 'observed share');
near($cls[0]['sd_z'], ($o - $pA) / sqrt($pA * (1 - $pA) / array_sum($tot)), 1e-12, 'Castaneda SD z by hand');
near($cls[0]['comparative_disparity'], ($pA - $o) / $pA, 1e-15, 'comparative disparity');
check($cls[0]['dispersion'] >= 0.0 && $cls[0]['p_quasi'] >= $cls[0]['p_exact_under'] - 1.0, 'quasi test computed');
$mix = Disparity::mixture(12, [0.3]);
$bin = Mathx::binomPmf(12, 0.3);
check(max(array_map(static fn ($u, $v) => abs($u - $v), $mix, $bin)) < 1e-15, 'mixture of one draw is the binomial');
near(Disparity::pmfMean($bin), 3.6, 1e-12, 'pmf mean = n p');
check(Disparity::pmfQuantile($bin, 0.5) === 4 || Disparity::pmfQuantile($bin, 0.5) === 3, 'pmf median');
$pan = $an->panels();
near(array_sum($pan[0]['jury']), 1.0, 1e-12, 'jury predictive pmf sums to 1');

// ---------------------------------------------------------------- command line and report
section('command line');
[$code, $out] = cli(['check', '-'], $small);
check($code === 0 && str_contains($out, 'Small Test Court'), 'check from standard input');
[$code] = cli(['frobnicate']);
check($code === 2, 'unknown command exits 2');
[$code, , $err] = cli(['disparity', '--evil', '-'], $small);
check($code === 1 && str_contains($err, 'unknown option'), 'unknown option refused');
[$code, , $err] = cli(['disparity', '--draws', '5', '-'], $small);
check($code === 1 && str_contains($err, '20 to 2000'), '--draws bounded');
[$code, , $err] = cli(['disparity', '--draws', '1e9', '-'], $small);
check($code === 1, '--draws must be a plain number');
[$code, , $err] = cli(['remedy', '--budget', 'NaN', '-'], $small);
check($code === 1, '--budget refuses NaN');
[$code, , $err] = cli(['check', "$tmp/missing.txt"]);
check($code === 1 && str_contains($err, 'not a regular file'), 'missing file refused');
[$code, , $err] = cli(['check', $tmp]);
check($code === 1 && str_contains($err, 'not a regular file'), 'directory refused');
file_put_contents("$tmp/court.txt", $small);
@symlink("$tmp/court.txt", "$tmp/link.txt");
if (is_link("$tmp/link.txt")) {
    [$code, , $err] = cli(['check', "$tmp/link.txt"]);
    check($code === 1, 'symbolic link refused as input');
}
[$code, $out] = cli(['disparity', '--json', '--draws', '40', "$tmp/court.txt"]);
$j = json_decode($out, true);
check($code === 0 && is_array($j) && isset($j['model'][1]['rr']), 'disparity --json is valid JSON');
[$code, $out] = cli(['decompose', '--json', '--split', '--draws', '40', "$tmp/court.txt"]);
check($code === 0 && is_array(json_decode($out, true)), 'decompose --json --split');
[$code, $out] = cli(['decompose', '--group', 'B', '--draws', '40', "$tmp/court.txt"]);
check($code === 0 && str_contains($out, 'B: eligible') && !str_contains($out, 'A: eligible'), 'decompose --group');
[$code, , $err] = cli(['decompose', '--group', 'Z', "$tmp/court.txt"]);
check($code === 1 && str_contains($err, 'unknown group'), 'unknown --group refused');
[$code, $out] = cli(['simulate', '--scenario', 'random', '--seed', '3', '--areas', '3']);
check($code === 0 && Court::parse($out)->areaCount() === 3, 'simulate writes a file the parser reads');
[$code, , $err] = cli(['simulate', '--scenario', '../../etc']);
check($code === 1, 'bad scenario refused');
[$code, , $err] = cli(['report', '--out', "$tmp/x.txt", "$tmp/court.txt"]);
check($code === 1 && str_contains($err, '.html'), 'report output must be .html');
@symlink("$tmp/court.txt", "$tmp/trap.html");
if (is_link("$tmp/trap.html")) {
    [$code] = cli(['report', '--out', "$tmp/trap.html", '--draws', '40', "$tmp/court.txt"]);
    check($code === 1 && file_get_contents("$tmp/court.txt") === $small, 'report refuses to write through a symbolic link');
}
[$code, , $err] = cli(['report', '--out', "$tmp/nope/r.html", "$tmp/court.txt"]);
check($code === 1, 'report refuses a missing folder');

section('HTML report: escaping and Content-Security-Policy');
$evil = str_replace('court Small Test Court', 'court <script>alert(1)</script> & "Co"', $small);
file_put_contents("$tmp/evil.txt", $evil);
[$code] = cli(['report', '--out', "$tmp/r.html", '--draws', '40', "$tmp/evil.txt"]);
$html = (string) @file_get_contents("$tmp/r.html");
check($code === 0 && $html !== '', 'report written');
check(!str_contains($html, '<script'), 'no script element anywhere, even from a hostile court name');
check(str_contains($html, '&lt;script&gt;alert(1)&lt;/script&gt; &amp; &quot;Co&quot;'), 'court name is escaped');
check(!preg_match('/\sstyle="/', $html), 'no inline style attributes (CSP would block them)');
check(preg_match("/style-src 'sha256-([A-Za-z0-9+\\/=]+)'/", $html, $mm) === 1 && preg_match('/<style>(.*?)<\/style>/s', $html, $ss) === 1 && base64_encode(hash('sha256', $ss[1], true)) === $mm[1], 'CSP hash matches the stylesheet');
check(str_contains($html, "default-src 'none'") && !preg_match('/(src|href)="(https?:)?\/\//', $html), 'nothing is loaded from elsewhere');
check(HtmlReport::e('<a href="x">') === '&lt;a href=&quot;x&quot;&gt;', 'escape helper');

echo "\n$checks checks, $failed failed\n";
exit($failed === 0 ? 0 : 1);
