use v5.36;
use FindBin qw($RealBin);
use lib "$RealBin/../lib";
use Test::More;
use Redspout::EP qw(ep_run ep_predict);
use Redspout::Linalg qw(chol_safe chol_solve chol_logdet dot);
use Redspout::Normal qw(Phi phi);
use Redspout::Model qw(posterior kcov);
use Redspout::Synth qw(make_village);

# 1. With Gaussian observations EP is exact GP regression (closed form).
my @x = (0, 0.4, 1.1, 1.9, 2.5, 3.3);
my @y = (0.2, -0.1, 0.9, 1.4, 0.8, -0.3);
my $s = 0.25;
my @K = map { my $i = $_; [ map { 1.3 * exp(-abs($x[$i] - $x[$_]) / 0.8) } 0 .. $#x ] } 0 .. $#x;
my $st = ep_run(\@K, [ map { { type => 'gauss', y => $y[$_], s => $s } } 0 .. $#x ]);
my @Ky = map { my $i = $_; [ map { $K[$i][$_] + ($i == $_ ? $s * $s : 0) } 0 .. $#x ] } 0 .. $#x;
my ($L) = chol_safe(\@Ky);
my $a = chol_solve($L, \@y);
my $lml = -0.5 * dot(\@y, $a) - 0.5 * chol_logdet($L) - @x / 2 * log(2 * 3.14159265358979);
cmp_ok(abs($st->{logZ} - $lml), '<', 1e-9, 'EP evidence = exact GP evidence');
my @ks = map { 1.3 * exp(-abs(1.5 - $x[$_]) / 0.8) } 0 .. $#x;
my ($m, $v) = ep_predict($st, \@ks, 1.3);
my $ve = 1.3 - dot(\@ks, chol_solve($L, \@ks));
cmp_ok(abs($m - dot(\@ks, $a)), '<', 1e-10, 'EP mean = exact');
cmp_ok(abs($v - $ve), '<', 1e-10, 'EP variance = exact');

# 2. One censored observation: EP is exact (one site, moment matching).
my ($k0, $lo, $hi, $sd) = (1.5, 0.5, 1.5, 0.3);
my $s1 = ep_run([ [$k0] ], [ { type => 'interval', a => $lo, b => $hi, s => $sd } ]);
my $S = sqrt($k0 + $sd * $sd);
my $Zx = Phi($hi / $S) - Phi($lo / $S);
cmp_ok(abs($s1->{logZ} - log $Zx), '<', 1e-10, 'single-site evidence exact');

# 3. Two and three censored observations: EP against brute-force grid
#    integration of the true posterior (EP is an approximation; it should be
#    close, as R&W and Kuss & Rasmussen 2005 report for probit models).
sub brute2 ($K, $sites, $kst, $kss) {
    # posterior of f* given censored f1, f2: integrate over (f1, f2)
    my ($L) = chol_safe($K);
    my $n = 140;
    my ($Z, $M, $M2) = (0, 0, 0);
    my @A = map { $_ * 0.08 - 5.6 } 0 .. $n;
    my $kinv = chol_solve($L, $kst);
    my $cv = $kss - dot($kst, $kinv);
    for my $u (@A) {
        for my $w (@A) {
            my @f = ($L->[0][0] * $u, $L->[1][0] * $u + $L->[1][1] * $w);
            my $p = phi($u) * phi($w);
            for my $i (0, 1) {
                my $q = $sites->[$i];
                $p *= (defined $q->{b} ? Phi(($q->{b} - $f[$i]) / $q->{s}) : 1)
                    - (defined $q->{a} ? Phi(($q->{a} - $f[$i]) / $q->{s}) : 0);
            }
            my $cm = 0;
            my $al = chol_solve($L, \@f);
            $cm = dot($kst, $al);
            $Z += $p; $M += $p * $cm; $M2 += $p * ($cm * $cm + $cv);
        }
    }
    my $mean = $M / $Z;
    return ($mean, $M2 / $Z - $mean * $mean);
}
my @K2 = ([ 1.0, 0.6 ], [ 0.6, 1.2 ]);
for my $case ([ [ 0.5, undef ], [ undef, -0.2 ] ], [ [ -1, 0 ], [ 0.2, 1.2 ] ], [ [ 1.5, undef ], [ 1.0, undef ] ]) {
    my @sites = map { { type => 'interval', a => $_->[0], b => $_->[1], s => 0.3 } } @$case;
    my $e = ep_run(\@K2, \@sites);
    my @kst = (0.5, 0.45);
    my ($em, $ev) = ep_predict($e, \@kst, 1.0);
    my ($bm, $bv) = brute2(\@K2, \@sites, \@kst, 1.0);
    cmp_ok(abs($em - $bm), '<', 0.001, "EP mean within 0.001 of brute force ($em vs $bm)");
    cmp_ok(abs($ev - $bv) / $bv, '<', 0.003, "EP variance within 0.3% of brute force ($ev vs $bv)");
    ok($e->{converged}, 'EP converged');
}

# 4. Warm start reaches the same fixed point in fewer sweeps.
my $vil = make_village(seed => 5, n => 60);
my $hp = { sigma => 1, lh => 250, lz => 35, tau => 0.35, sk => 0.3 };
my $p1 = posterior($vil, $hp, [ 0, 10, 25, 50, 100, 250, 500 ]);
my $p2 = posterior($vil, $hp, [ 0, 10, 25, 50, 100, 250, 500 ], warm => { ttau => $p1->{ep}{ttau}, tnu => $p1->{ep}{tnu} });
cmp_ok(abs($p1->logZ - $p2->logZ), '<', 1e-5, 'warm start: same evidence');
ok($p2->{ep}{sweeps} <= 2, 'warm start: converges at once');
ok($p1->{ep}{converged}, 'cold start converged');

# 5. Predicting at a training well returns that well's own posterior, which
#    is tighter than predicting a new well at the same spot.
my ($t) = grep { $_->{test} eq "kit" } @$vil;
my ($mt, $vt) = $p1->predict($t);
my ($mn, $vn) = $p1->predict({ x => $t->{x}, y => $t->{y}, depth => $t->{depth} });
ok($vt < $vn, 'a tested well is better known than a new well beside it');
# joint covariance is symmetric and positive on the diagonal
my ($jm, $C) = $p1->joint([ @$vil[ 0 .. 9 ] ]);
my $asym = 0;
for my $i (0 .. 9) { for my $j (0 .. 9) { $asym = abs($C->[$i][$j] - $C->[$j][$i]) if abs($C->[$i][$j] - $C->[$j][$i]) > $asym } }
cmp_ok($asym, '<', 1e-12, 'joint covariance symmetric');
ok(!grep({ $C->[$_][$_] <= 0 } 0 .. 9), 'joint variances positive');
done_testing;
