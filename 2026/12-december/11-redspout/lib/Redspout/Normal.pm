package Redspout::Normal;
# Normal-distribution numerics that stay accurate far into the tails:
# log Phi, interval-censored likelihood moments (the EP site update),
# the inverse CDF and Gauss-Hermite quadrature.
use v5.36;
use POSIX ();
use Exporter 'import';
our @EXPORT_OK = qw(Phi logPhi phi logphi interval_moments gauss_moments
  inv_Phi gauss_hermite log1mexp);

use constant LOG_SQRT_2PI => 0.918938533204672741780329736406;
use constant SQRT2        => 1.41421356237309504880168872421;

sub phi ($z)    { return exp(-0.5 * $z * $z - LOG_SQRT_2PI) }
sub logphi ($z) { return -0.5 * $z * $z - LOG_SQRT_2PI }

# Standard normal CDF via the C library's erfc (correct to ~1 ulp over the
# range where the result is representable).
sub Phi ($z) {
    return 0.0 if $z == -9**9**9;
    return 1.0 if $z == 9**9**9;
    return 0.5 * POSIX::erfc(-$z / SQRT2);
}

# log Phi(z). For z < -30 erfc would underflow, so use the asymptotic series
# of the Mills ratio (Abramowitz & Stegun 26.2.12).
sub logPhi ($z) {
    return -9**9**9 if $z == -9**9**9;
    return 0.0      if $z == 9**9**9;
    if ($z > 5) {
        my $q = 0.5 * POSIX::erfc($z / SQRT2);    # upper tail, tiny
        return log1p_neg($q);
    }
    return log(0.5 * POSIX::erfc(-$z / SQRT2)) if $z > -30;
    my $z2 = $z * $z;
    my $s  = 1 - 1 / $z2 + 3 / ($z2 * $z2) - 15 / ($z2 * $z2 * $z2) + 105 / ($z2**4);
    return logphi($z) - log(-$z) + log($s);
}

sub log1p_neg ($q) {    # log(1 - q) for small q
    return $q < 1e-5 ? -$q - $q * $q / 2 - $q**3 / 3 : log(1 - $q);
}

# log(1 - exp(d)) for d <= 0 (Maechler 2012).
sub log1mexp ($d) {
    return -9**9**9 if $d >= 0;
    return $d > -0.693147180559945 ? log(-POSIX::expm1($d)) : log1p_neg(exp($d));
}

# Moments of an interval-censored observation under a Gaussian cavity.
# Likelihood: P(a < f + e <= b), e ~ N(0, s^2); cavity f ~ N(mu, v).
# Returns (log Z, d log Z / d mu, d^2 log Z / d mu^2). a or b may be undef
# for an open end. Works in log space and reflects the interval so the
# larger tail mass is always the one evaluated directly.
sub interval_moments ($mu, $v, $a, $b, $s) {
    my $S  = sqrt($v + $s * $s);
    my $za = defined $a ? ($a - $mu) / $S : -9**9**9;
    my $zb = defined $b ? ($b - $mu) / $S : 9**9**9;
    die "empty interval\n" if $za >= $zb;
    my $sign = 1;
    if ($za + $zb > 0) { ($za, $zb) = (-$zb, -$za); $sign = -1 }
    my $lb = logPhi($zb);
    my $logZ = $za == -9**9**9 ? $lb : $lb + log1mexp(logPhi($za) - $lb);
    my $ra  = $za == -9**9**9 ? 0 : exp(logphi($za) - $logZ);
    my $rb  = $zb == 9**9**9  ? 0 : exp(logphi($zb) - $logZ);
    my $zra = $za == -9**9**9 ? 0 : $za * $ra;
    my $zrb = $zb == 9**9**9  ? 0 : $zb * $rb;
    my $alpha = ($ra - $rb) / $S;
    my $d2    = ($zra - $zrb) / ($S * $S) - $alpha * $alpha;
    return ($logZ, $sign * $alpha, $d2);
}

# Same for an exact Gaussian observation y = f + e, e ~ N(0, s^2).
sub gauss_moments ($mu, $v, $y, $s) {
    my $t = $v + $s * $s;
    my $r = $y - $mu;
    return (-0.5 * $r * $r / $t - 0.5 * log($t) - LOG_SQRT_2PI, $r / $t, -1 / $t);
}

# Inverse normal CDF: Acklam's rational approximation, then one Halley step
# against erfc, giving full double precision.
my @A = (-3.969683028665376e+01, 2.209460984245205e+02, -2.759285104469687e+02,
    1.383577518672690e+02, -3.066479806614716e+01, 2.506628277459239e+00);
my @B = (-5.447609879822406e+01, 1.615858368580409e+02, -1.556989798598866e+02,
    6.680131188771972e+01, -1.328068155288572e+01);
my @C = (-7.784894002430293e-03, -3.223964580411365e-01, -2.400758277161838e+00,
    -2.549732539343734e+00, 4.374664141464968e+00, 2.938163982698783e+00);
my @D = (7.784695709041462e-03, 3.224671290700398e-01, 2.445134137142996e+00,
    3.754408661907416e+00);

sub inv_Phi ($p) {
    die "inv_Phi needs 0 < p < 1\n" unless $p > 0 && $p < 1;
    my $x;
    if ($p < 0.02425) {
        my $q = sqrt(-2 * log($p));
        $x = ((((($C[0] * $q + $C[1]) * $q + $C[2]) * $q + $C[3]) * $q + $C[4]) * $q + $C[5])
          / (((($D[0] * $q + $D[1]) * $q + $D[2]) * $q + $D[3]) * $q + 1);
    }
    elsif ($p > 1 - 0.02425) {
        my $q = sqrt(-2 * log(1 - $p));
        $x = -((((($C[0] * $q + $C[1]) * $q + $C[2]) * $q + $C[3]) * $q + $C[4]) * $q + $C[5])
          / (((($D[0] * $q + $D[1]) * $q + $D[2]) * $q + $D[3]) * $q + 1);
    }
    else {
        my $q = $p - 0.5;
        my $r = $q * $q;
        $x = ((((($A[0] * $r + $A[1]) * $r + $A[2]) * $r + $A[3]) * $r + $A[4]) * $r + $A[5]) * $q
          / ((((($B[0] * $r + $B[1]) * $r + $B[2]) * $r + $B[3]) * $r + $B[4]) * $r + 1);
    }
    my $e = Phi($x) - $p;
    my $u = $e * exp(0.5 * $x * $x + LOG_SQRT_2PI);
    return $x - $u / (1 + $x * $u / 2);
}

# Gauss-Hermite nodes and weights for integrals against the STANDARD NORMAL
# density: E[g(Z)] ~= sum w_i g(x_i). Newton iteration on the orthonormal
# Hermite recurrence (Press et al., Numerical Recipes, gauher).
my %GH_CACHE;

sub gauss_hermite ($n) {
    die "gauss_hermite: 1..64 nodes\n" unless $n >= 1 && $n <= 64 && $n == int $n;
    return @{ $GH_CACHE{$n} } if $GH_CACHE{$n};
    my $PIM4 = 0.7511255444649425;    # pi^(-1/4)
    my (@x, @w);
    my $m = int(($n + 1) / 2);
    my $z;
    for my $i (1 .. $m) {
        if    ($i == 1) { $z = sqrt(2 * $n + 1) - 1.85575 * (2 * $n + 1)**(-0.16667) }
        elsif ($i == 2) { $z -= 1.14 * $n**0.426 / $z }
        elsif ($i == 3) { $z = 1.86 * $z - 0.86 * $x[0] }
        elsif ($i == 4) { $z = 1.91 * $z - 0.91 * $x[1] }
        else            { $z = 2.0 * $z - $x[ $i - 3 ] }
        my $pp;
        for (1 .. 100) {
            my ($p1, $p2) = ($PIM4, 0);
            for my $j (1 .. $n) {
                my $p3 = $p2;
                $p2 = $p1;
                $p1 = $z * sqrt(2 / $j) * $p2 - sqrt(($j - 1) / $j) * $p3;
            }
            $pp = sqrt(2 * $n) * $p2;
            my $z1 = $z;
            $z = $z1 - $p1 / $pp;
            last if abs($z - $z1) <= 3e-14;
        }
        $x[ $i - 1 ] = $z;
        $w[ $i - 1 ] = 2 / ($pp * $pp);
    }
    # convert from weight exp(-t^2) to the standard normal: x = sqrt2 t, w/sqrt(pi)
    my (@X, @W);
    for my $i (0 .. $m - 1) {
        my $xx = $x[$i] * SQRT2;
        my $ww = $w[$i] / sqrt(4 * atan2(1, 1));
        push @X, $xx, -$xx;
        push @W, $ww, $ww;
    }
    if ($n % 2) { pop @X; pop @W; $X[-1] = 0 if abs($X[-1]) < 1e-15 }
    $GH_CACHE{$n} = [ \@X, \@W ];
    return (\@X, \@W);
}

1;
