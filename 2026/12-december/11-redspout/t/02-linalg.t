use v5.36;
use FindBin qw($RealBin);
use lib "$RealBin/../lib";
use Test::More;
use Redspout::Linalg qw(cholesky chol_safe fwd_solve bwd_solve_t chol_solve chol_logdet dot mat_vec);
use Redspout::Rng;

my $rng = Redspout::Rng->new(42);
for my $n (1, 2, 5, 17) {
    my @M = map { [ map { $rng->normal } 1 .. $n ] } 1 .. $n;
    my @A;    # A = M M^T + n I is SPD
    for my $i (0 .. $n - 1) {
        for my $j (0 .. $n - 1) { $A[$i][$j] = dot($M[$i], $M[$j]) + ($i == $j ? $n : 0) }
    }
    my $L = cholesky(\@A);
    my $err = 0;
    for my $i (0 .. $n - 1) {
        for my $j (0 .. $i) {
            my $s = 0;
            $s += $L->[$i][$_] * $L->[$j][$_] for 0 .. $j;
            $err = abs($s - $A[$i][$j]) if abs($s - $A[$i][$j]) > $err;
        }
    }
    cmp_ok($err, '<', 1e-10, "L L^T = A (n=$n)");
    my @b = map { $rng->normal } 1 .. $n;
    my $x = chol_solve($L, \@b);
    my $r = mat_vec(\@A, $x);
    my $e = 0;
    $e += abs($r->[$_] - $b[$_]) for 0 .. $n - 1;
    cmp_ok($e, '<', 1e-9, "A x = b (n=$n)");
    my $y = fwd_solve($L, \@b);
    my $z = bwd_solve_t($L, $y);
    is_deeply([ map { sprintf '%.10f', $_ } @$z ], [ map { sprintf '%.10f', $_ } @$x ], 'two solves = chol_solve');
}
# log det of a diagonal matrix
my $L = cholesky([ [ 4, 0 ], [ 0, 9 ] ]);
cmp_ok(abs(chol_logdet($L) - log 36), '<', 1e-14, 'log det');
eval { cholesky([ [ 1, 2 ], [ 2, 1 ] ]) };
like($@, qr/not positive definite/, 'indefinite matrix refused');
# a singular PSD matrix succeeds with jitter
my ($L2, $j) = chol_safe([ [ 1, 1 ], [ 1, 1 ] ]);
ok($j > 0, 'jitter added for a singular matrix');
eval { chol_safe([ [ -1, 0 ], [ 0, -1 ] ]) };
like($@, qr/not positive definite/, 'negative definite refused even with jitter');
done_testing;
