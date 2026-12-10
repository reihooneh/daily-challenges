use v5.36;
use FindBin qw($RealBin);
use lib "$RealBin/../lib";
use Test::More;
use Redspout::Normal qw(Phi logPhi phi inv_Phi gauss_hermite interval_moments gauss_moments);

# published values (Abramowitz & Stegun table 26.1)
cmp_ok(abs(Phi(1.96) - 0.9750021048517795), '<', 1e-14, 'Phi(1.96)');
cmp_ok(abs(Phi(-3) - 0.0013498980316301), '<', 1e-15, 'Phi(-3)');
is(Phi(0), 0.5, 'Phi(0)');

# log Phi: continuous across its branches and right in the far tail
for my $z (-29.999, -30.001, 4.999, 5.001) {
    my $a = logPhi($z);
    my $b = logPhi($z + 1e-6);
    cmp_ok(abs($a - $b), '<', 1e-3 * (1 + abs $z), "logPhi continuous near $z");
}
# Mills ratio asymptote: log Phi(-40) = -804.608442013754 (mpmath)
cmp_ok(abs(logPhi(-40) - -804.608442013754), '<', 1e-9, 'logPhi(-40)');
cmp_ok(abs(logPhi(8) + 6.22096057427178e-16), "<", 1e-25, 'logPhi upper tail');

for my $p (1e-12, 1e-5, 0.01, 0.3, 0.5, 0.9, 0.999999) {
    cmp_ok(abs(Phi(inv_Phi($p)) - $p) / $p, '<', 1e-12, "inv_Phi round trip $p");
}
eval { inv_Phi(0) };
like($@, qr/0 < p < 1/, 'inv_Phi rejects 0');

# Gauss-Hermite is exact for polynomials up to degree 2n-1 (normal moments)
my ($X, $W) = gauss_hermite(12);
my @mom = (1, 0, 1, 0, 3, 0, 15, 0, 105, 0, 945);
for my $k (0 .. 10) {
    my $s = 0;
    $s += $W->[$_] * $X->[$_]**$k for 0 .. $#$X;
    cmp_ok(abs($s - $mom[$k]), '<', 1e-9 * (1 + $mom[$k]), "GH moment $k");
}
my ($X7) = gauss_hermite(7);
is(scalar @$X7, 7, 'odd node count');

# interval moments against brute-force quadrature of the tilted density
sub brute ($mu, $v, $a, $b, $s) {
    my ($Z, $M1, $M2) = (0, 0, 0);
    my $sd = sqrt $v;
    my $n = 20000;
    my $h = 24 * $sd / $n;
    for my $i (0 .. $n) {
        my $f = $mu - 12 * $sd + $i * $h;
        my $lik = (defined $b ? Phi(($b - $f) / $s) : 1) - (defined $a ? Phi(($a - $f) / $s) : 0);
        my $w = phi(($f - $mu) / $sd) / $sd * $lik * $h * (($i == 0 || $i == $n) ? 0.5 : 1);
        $Z += $w; $M1 += $w * $f; $M2 += $w * $f * $f;
    }
    my $m = $M1 / $Z;
    return ($Z, $m, $M2 / $Z - $m * $m);
}
for my $c ([ 0, 1, -0.5, 0.7, 0.3 ], [ 2, 0.5, undef, 1, 0.2 ], [ -1, 2, 3, undef, 0.4 ],
    [ 0, 1, 4, 5, 0.3 ], [ 1, 0.3, -1, -0.2, 0.1 ]) {
    my ($mu, $v, $a, $b, $s) = @$c;
    my ($lz, $al, $d2) = interval_moments($mu, $v, $a, $b, $s);
    my ($Z, $m, $var) = brute($mu, $v, $a, $b, $s);
    cmp_ok(abs(exp($lz) - $Z) / $Z, '<', 1e-6, "Z matches quadrature (@{[map {$_//'inf'} @$c]})");
    cmp_ok(abs($mu + $v * $al - $m), '<', 1e-6, 'tilted mean');
    cmp_ok(abs($v + $v * $v * $d2 - $var), '<', 1e-6, 'tilted variance');
}
# far tail: finite and sensible where naive formulas give 0/0
my ($lz, $al, $d2) = interval_moments(0, 1, 40, 41, 0.1);
ok($lz < -700 && $lz > -900, 'far-tail log Z finite');
cmp_ok(abs($al - 40), '<', 1, 'far-tail mean pulled to the interval');
ok($d2 < 0 && $d2 > -1.0001, 'far-tail curvature in range');
# reflection symmetry
my @p = interval_moments(0.3, 0.8, -1, 2, 0.2);
my @q = interval_moments(-0.3, 0.8, -2, 1, 0.2);
cmp_ok(abs($p[0] - $q[0]), '<', 1e-12, 'reflection: same Z');
cmp_ok(abs($p[1] + $q[1]), '<', 1e-12, 'reflection: mirrored slope');
eval { interval_moments(0, 1, 2, 1, 0.1) };
like($@, qr/empty interval/, 'empty interval rejected');
my @g = gauss_moments(1, 2, 3, 1);
cmp_ok(abs($g[1] - 2 / 3), '<', 1e-15, 'Gaussian site slope');
done_testing;
