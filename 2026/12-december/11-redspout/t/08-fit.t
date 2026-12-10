use v5.36;
use FindBin qw($RealBin);
use lib "$RealBin/../lib";
use Test::More;
use Redspout::Fit qw(nelder_mead fit_variogram variogram fit_hyper laplace_se log_prior);
use Redspout::Synth qw(make_village TRUE_HYPER);

# Nelder-Mead on Rosenbrock's function
my ($x, $f) = nelder_mead(sub ($p) { 100 * ($p->[1] - $p->[0]**2)**2 + (1 - $p->[0])**2 }, [ -1.2, 1 ],
    max_evals => 2000, tol => 1e-14, step => 0.5);
cmp_ok(abs($x->[0] - 1) + abs($x->[1] - 1), '<', 1e-3, 'Rosenbrock minimum found');
# and a 5-D quadratic
my ($y) = nelder_mead(sub ($p) { my $s = 0; $s += ($p->[$_] - $_)**2 * (1 + $_) for 0 .. 4; $s }, [ (0) x 5 ],
    max_evals => 3000, tol => 1e-14);
cmp_ok(abs($y->[$_] - $_), '<', 1e-3, "5-D quadratic coordinate $_") for 0 .. 4;

# variogram fit recovers an exact exponential model
my @vg = map { my $h = 40 * $_; [ $h, 0.3 + 1.2 * (1 - exp(-$h / 200)), 50 ] } 1 .. 12;
my $vf = fit_variogram(\@vg);
cmp_ok(abs($vf->{nugget} - 0.3), '<', 0.02, 'nugget');
cmp_ok(abs($vf->{psill} - 1.2), '<', 0.05, 'partial sill');
cmp_ok(abs($vf->{range} - 200) / 200, '<', 0.06, 'range (grid of 8% steps)');
is(fit_variogram([ [ 1, 1, 5 ] ]), undef, 'too few lags');

# the prior peaks at its medians
my $h0 = { sigma => 1, lh => 300, lz => 40, tau => 0.4, sk => 0.3 };
cmp_ok(abs(log_prior($h0)), '<', 1e-12, 'log prior 0 at the medians');
ok(log_prior({ %$h0, lh => 5000 }) < -2, 'far from the median is penalised');

# end-to-end MAP fit on a small village: finite, sensible, better than start
my $v = make_village(seed => 4, n => 70);
my $fit = fit_hyper($v, [ 0, 10, 25, 50, 100, 250, 500 ], max_evals => 60);
my $h = $fit->{hyper};
ok($h->{$_} > 0, "$_ positive") for qw(sigma lh lz tau sk);
cmp_ok($h->{lh}, '>', 50, 'sideways range not collapsed');
cmp_ok($h->{lh}, '<', 3000, 'sideways range not exploded');
my $start = Redspout::Model::posterior($v, $fit->{start}, [ 0, 10, 25, 50, 100, 250, 500 ]);
cmp_ok($fit->{logpost}, '>=', $start->logZ + log_prior($fit->{start}) - 1e-6, 'MAP at least as good as the start');
my $fixed = fit_hyper($v, [ 0, 10, 25, 50, 100, 250, 500 ], max_evals => 30, fix => { sk => 1 });
is($fixed->{hyper}{sk}, $fixed->{start}{sk}, 'fixed parameter left alone');
my $se = laplace_se($fit);
ok(!$se || !grep({ !defined || $_ < 0 } values %$se), 'Laplace errors non-negative when defined');
done_testing;
