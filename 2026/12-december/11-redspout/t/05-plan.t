use v5.36;
use FindBin qw($RealBin);
use lib "$RealBin/../lib";
use Test::More;
use Redspout::Synth qw(make_village TRUE_HYPER);
use Redspout::Model qw(posterior);
use Redspout::Plan qw(plan_tests plan_state exact_value exact_batch_value bayes_loss);

my $levels = [ 0, 10, 25, 50, 100, 250, 500 ];
my $v = make_village(seed => 21, n => 40, tested => 0.5);
my $post = posterior($v, TRUE_HYPER, $levels);
my $st = plan_state($post);
ok(@{ $st->{cand} } >= 5, 'enough candidates');

# Bayes loss: the min of the two decision losses, zero when certain
cmp_ok(abs(bayes_loss(3, 10, 1e-6, log 50, 0.2)), '<', 1e-12, 'certain unsafe -> no loss');
cmp_ok(abs(bayes_loss(3, -10, 1e-6, log 50, 0.2)), '<', 1e-12, 'certain safe -> no loss');
cmp_ok(abs(bayes_loss(1, log 50, 1, log 50, 0.2) - 0.1), '<', 1e-12, 'p = 1/2 -> min(0.5, 0.1)');

# Value of information is never negative (Jensen: the Bayes loss is concave
# in the belief), and a single-test batch equals the single-test value.
for my $c (@{ $st->{cand} }) {
    cmp_ok(exact_value($st, $c), '>=', -1e-9, "EVSI >= 0 at $st->{A}[$c]{id}");
}
my $c0 = $st->{cand}[0];
cmp_ok(abs(exact_batch_value($st, [$c0]) - exact_value($st, $c0)), '<', 1e-9, 'batch of one = single value');

# A test whose kit error is enormous is worth (almost) nothing.
my %noisy = %$st;
$noisy{sk} = 50;
cmp_ok(exact_value(\%noisy, $c0), '<', 1e-3 * (1 + exact_value($st, $c0)), 'useless kit -> ~zero value');

# Greedy batch against brute force: among all pairs of candidates, the
# exact (outcome-enumerated) value of the greedy pair is close to the best.
my @cand = @{ $st->{cand} }[ 0 .. 7 ];
my %sub = (%$st, cand => \@cand);
my $plan = plan_tests($post, k => 2, state => \%sub);
my @pick = map { $_->{idx} } @{ $plan->{picks} };
my $greedy = exact_batch_value($st, \@pick);
my $best = 0;
for my $i (0 .. $#cand) {
    for my $j ($i + 1 .. $#cand) {
        my $x = exact_batch_value($st, [ @cand[ $i, $j ] ]);
        $best = $x if $x > $best;
    }
}
cmp_ok($greedy, '>=', 0.9 * $best, "greedy pair reaches >= 90% of the best pair ($greedy vs $best)");
# the Gaussian preposterior gain of the first pick tracks its exact value
my $p1 = $plan->{picks}[0];
cmp_ok(abs($p1->{gain} - $p1->{exact_single}) / $p1->{exact_single}, '<', 0.25,
    "preposterior approximation within 25% of exact ($p1->{gain} vs $p1->{exact_single})");
# picks are distinct and gains add up
my $full = plan_tests($post, k => 5, state => $st);
my %seen;
ok(!grep({ $seen{ $_->{idx} }++ } @{ $full->{picks} }), 'no well picked twice');
my $sum = 0;
$sum += $_->{gain} for @{ $full->{picks} };
cmp_ok(abs($sum - $full->{picks}[-1]{cumulative}), '<', 1e-9, 'cumulative = sum of gains');
cmp_ok($full->{picks}[-1]{cumulative}, '<=', $full->{loss_before} + 1e-9, 'cannot remove more loss than exists');
done_testing;
