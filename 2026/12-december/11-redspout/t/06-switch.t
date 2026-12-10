use v5.36;
use FindBin qw($RealBin);
use lib "$RealBin/../lib";
use Test::More;
use Redspout::Switch qw(min_cost_flow plan_switch);
use Redspout::Rng;

# Textbook instance (Ahuja et al. style): 4 nodes, send 4 units 0 -> 3.
my ($f, $c) = min_cost_flow(4, [ [ 0, 1, 2, 1 ], [ 0, 2, 3, 2 ], [ 1, 2, 1, 1 ], [ 1, 3, 2, 3 ], [ 2, 3, 3, 1 ] ], 0, 3, 4);
is($f, 4, 'max flow 4');
is($c, 13, 'min cost 13: three units at cost 3, one at cost 4');

# Random assignment instances against brute-force enumeration: groups of
# households choose stay or one receiver, receivers have capacities.
my $rng = Redspout::Rng->new(3);
for my $trial (1 .. 40) {
    my $G = 2 + $rng->below(3);    # groups
    my $R = 1 + $rng->below(3);    # receivers
    my @size = map { 1 + $rng->below(3) } 1 .. $G;
    my @cap  = map { $rng->below(4) } 1 .. $R;
    my @stay = map { 1 + 9 * $rng->uniform } 1 .. $G;
    my @mv   = map { [ map { $rng->uniform < 0.8 ? 9 * $rng->uniform : undef } 1 .. $R ] } 1 .. $G;
    # flow model
    my @e;
    my $n = 2 + $G + $R;
    for my $g (0 .. $G - 1) {
        push @e, [ 0, 2 + $g, $size[$g], 0 ], [ 2 + $g, 1, $size[$g], $stay[$g] ];
        for my $r (0 .. $R - 1) { push @e, [ 2 + $g, 2 + $G + $r, $size[$g], $mv[$g][$r] ] if defined $mv[$g][$r] }
    }
    push @e, [ 2 + $G + $_, 1, $cap[$_], 0 ] for 0 .. $R - 1;
    my $tot = 0; $tot += $_ for @size;
    my (undef, $cost) = min_cost_flow($n, \@e, 0, 1, $tot);
    # brute force: every household independently picks stay or a receiver
    my @hh = map { my $g = $_; ($g) x $size[$g] } 0 .. $G - 1;
    my $best = 9**9**9;
    my $opts = $R + 1;
    for my $code (0 .. $opts**@hh - 1) {
        my ($x, $sum, %use) = ($code, 0);
        my $okk = 1;
        for my $h (@hh) {
            my $ch = $x % $opts; $x = int($x / $opts);
            if ($ch == $R) { $sum += $stay[$h] }
            else {
                if (!defined $mv[$h][$ch] || ++$use{$ch} > $cap[$ch]) { $okk = 0; last }
                $sum += $mv[$h][$ch];
            }
        }
        $best = $sum if $okk && $sum < $best;
    }
    cmp_ok(abs($cost - $best), '<', 1e-9, "trial $trial: flow optimum = brute force");
}

# plan_switch respects walking distance, capacity and who may move
my @w = (
    { id => 'bad', x => 0, y => 0, depth => 20, users => 10 },
    { id => 'good', x => 100, y => 0, depth => 200, users => 5 },
    { id => 'far', x => 900, y => 0, depth => 200, users => 5 },
    { id => 'fine', x => 0, y => 50, depth => 20, users => 4 },
);
my %pred = ($w[0] => [ log 300, 0.1 ], $w[1] => [ log 3, 0.1 ], $w[2] => [ log 1, 0.1 ], $w[3] => [ log 20, 0.1 ]);
my $p = plan_switch(\@w, \%pred, capacity => 6, walk => 150);
my %to = map { ($_->{to}{id} => $_->{households}) } @{ $p->{moves} };
is($to{good}, 6, 'the cleanest reachable well is filled to capacity');
is($to{fine}, 4, 'the rest go to the next best reachable well');
ok(!$to{far}, 'nobody walks 900 m');
ok(!grep({ $_->{from}{id} eq 'fine' } @{ $p->{moves} }), 'households on a likely-safe well stay');
cmp_ok($p->{mean_after}, '<', $p->{mean_before}, 'expected exposure falls');
my $p0 = plan_switch(\@w, \%pred, capacity => 0);
is(scalar @{ $p0->{moves} }, 0, 'no capacity, no moves');
done_testing;
