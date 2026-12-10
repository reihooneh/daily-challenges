package Redspout::Linalg;
# Dense linear algebra in pure Perl: Cholesky with adaptive jitter,
# triangular solves and small helpers. Matrices are arrays of row arrays;
# Cholesky factors are ragged lower-triangular rows (row i has i+1 entries).
use v5.36;
use Exporter 'import';
our @EXPORT_OK = qw(cholesky chol_safe fwd_solve bwd_solve_t chol_solve chol_logdet
  dot mat_vec);

sub dot ($u, $v) {
    my $s = 0;
    $s += $u->[$_] * $v->[$_] for 0 .. $#$u;
    return $s;
}

sub mat_vec ($A, $x) {
    return [ map { dot($_, $x) } @$A ];
}

# Lower Cholesky factor of a symmetric positive-definite matrix. Dies if a
# pivot is not positive (the caller decides whether to add jitter).
sub cholesky ($A, $jitter = 0) {
    my $n = @$A;
    my @L;
    for my $i (0 .. $n - 1) {
        my $Ai = $A->[$i];
        my @Li;
        for my $j (0 .. $i) {
            my $Lj = $L[$j] // \@Li;
            my $s  = $Ai->[$j];
            $s -= $Li[$_] * $Lj->[$_] for 0 .. $j - 1;
            if ($j == $i) {
                $s += $jitter;
                die "matrix not positive definite (pivot $i)\n" unless $s > 0;
                $Li[$i] = sqrt $s;
            }
            else {
                $Li[$j] = $s / $Lj->[$j];
            }
        }
        $L[$i] = \@Li;
    }
    return \@L;
}

# Cholesky that retries with growing diagonal jitter (relative to the mean
# diagonal), as GP codes do for near-singular kernels. Returns (L, jitter).
sub chol_safe ($A) {
    my $n = @$A;
    return ([], 0) unless $n;
    my $md = 0;
    $md += $A->[$_][$_] for 0 .. $n - 1;
    $md /= $n;
    for my $rel (0, 1e-10, 1e-9, 1e-8, 1e-7, 1e-6, 1e-5, 1e-4) {
        my $L = eval { cholesky($A, $rel * $md) };
        return ($L, $rel * $md) if $L;
    }
    die "covariance matrix is not positive definite even with jitter\n";
}

# Solve L y = b (L lower triangular, ragged rows).
sub fwd_solve ($L, $b) {
    my @y;
    for my $i (0 .. $#$L) {
        my $Li = $L->[$i];
        my $s  = $b->[$i];
        $s -= $Li->[$_] * $y[$_] for 0 .. $i - 1;
        $y[$i] = $s / $Li->[$i];
    }
    return \@y;
}

# Solve L^T x = y.
sub bwd_solve_t ($L, $y) {
    my $n = @$L;
    my @x = @$y;
    for (my $i = $n - 1; $i >= 0; $i--) {
        $x[$i] /= $L->[$i][$i];
        my $xi = $x[$i];
        my $Li = $L->[$i];
        $x[$_] -= $Li->[$_] * $xi for 0 .. $i - 1;
    }
    return \@x;
}

sub chol_solve ($L, $b) { return bwd_solve_t($L, fwd_solve($L, $b)) }

sub chol_logdet ($L) {
    my $s = 0;
    $s += log $L->[$_][$_] for 0 .. $#$L;
    return 2 * $s;
}

1;
