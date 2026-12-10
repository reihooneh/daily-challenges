use v5.36;
use FindBin qw($RealBin);
use lib "$RealBin/../lib";
use Test::More;
use Redspout::Synth qw(make_village TRUE_HYPER);
use Redspout::Model qw(posterior);
use Redspout::Drill qw(depth_profile recommend_depth site_well);
use Redspout::Risk qw(village_risk quantile);
use Redspout::Normal qw(Phi);

my $levels = [ 0, 10, 25, 50, 100, 250, 500 ];
my $v = make_village(seed => 8, n => 70);
my $post = posterior($v, TRUE_HYPER, $levels);
my %pred = map { my ($m, $s) = $post->predict($_); ($_ => [ $m, $s ]) } @$v;

# depth profile: P(<=10) never exceeds P(<=50); intervals bracket the median
my $prof = depth_profile($post, 500, 400);
ok(!grep({ $_->{p_safe10} > $_->{p_safe} + 1e-12 } @$prof), 'P(<=10) <= P(<=50) at every depth');
ok(!grep({ !($_->{lo} < $_->{median} && $_->{median} < $_->{hi}) } @$prof), '90% interval brackets the median');
# deep water is cleaner in this village (as in the Bengal basin)
cmp_ok($prof->[-1]{p_safe}, '>', $prof->[2]{p_safe}, 'safer at 300 m than at 30 m');
my $rec = recommend_depth($prof, 0.9);
ok(!$rec || $rec->{p_safe} >= 0.9, 'recommended depth meets the target');
ok(!$rec || !grep({ $_->{depth} < $rec->{depth} && $_->{p_safe} >= 0.9 } @$prof), 'and is the shallowest that does');
is(recommend_depth([ { depth => 10, p_safe => 0.1 } ], 0.9), undef, 'none reaches the target');

# site search (with its pruning bound) against a hand-written exhaustive search
my %o = (cell => 100, capacity => 30, walk => 150, lambda => 10, target => 0.9, depths => [ 50, 100, 150, 200, 250 ]);
my $best = site_well($post, \%pred, %o);
ok($best, 'a site found');
# brute force over the grid by hand
my ($x0, $y0) = (9**9**9, 9**9**9);
for (@$v) { $x0 = $_->{x} if $_->{x} < $x0; $y0 = $_->{y} if $_->{y} < $y0 }
my $bf = 0;
for my $ix (0 .. 20) {
    for my $iy (0 .. 20) {
        my ($x, $y) = ($x0 + 100 * $ix, $y0 + 100 * $iy);
        next if $x > 1300 || $y > 900;
        my $r = recommend_depth(depth_profile($post, $x, $y, depths => $o{depths}), 0.9) or next;
        my $En = exp($r->{m} + $r->{v} / 2);
        my @g = sort { $b->[1] <=> $a->[1] } grep { $_->[2] <= 150 && $_->[0] }
          map { my $d = sqrt(($_->{x} - $x)**2 + ($_->{y} - $y)**2);
            [ $_->{users}, exp($pred{$_}[0] + $pred{$_}[1] / 2) - $En - 0.1 * $d, $d ] } @$v;
        my ($left, $tot) = (30, 0);
        for my $q (@g) { last if $left <= 0 || $q->[1] <= 0; my $t = $q->[0] < $left ? $q->[0] : $left; $tot += $t * $q->[1]; $left -= $t }
        $bf = $tot if $tot > $bf;
    }
}
cmp_ok(abs($best->{benefit} - $bf), '<', 1e-6, "site search = hand brute force ($best->{benefit} vs $bf)");

# quantiles
is(quantile([ 1, 2, 3, 4, 5 ], 0.5), 3, 'median');
is(quantile([ 1, 2, 3, 4, 5 ], 0.25), 2, 'quartile');
is(quantile([7], 0.9), 7, 'single value');

# risk: with every well measured almost exactly, the counts are deterministic
my @w = (
    { id => 'a', x => 0, y => 0, depth => 30, users => 2, test => 'lab', result => 120, censored => 0 },
    { id => 'b', x => 500, y => 0, depth => 30, users => 3, test => 'lab', result => 20, censored => 0 },
    { id => 'c', x => 0, y => 500, depth => 30, users => 1, test => 'lab', result => 5, censored => 0 },
);
my $tight = posterior(\@w, { sigma => 1, lh => 100, lz => 30, tau => 0.001, sk => 0.3 }, $levels);
my $r = village_risk($tight, draws => 300, hh => 5, ir => 2, bw => 50, sf => 1.5);
is($r->{people}, 30, 'people = households x 5');
cmp_ok(abs($r->{over50}{mean} - 10), '<', 0.5, 'people above 50 ~ 10');
cmp_ok(abs($r->{over10}{mean} - 25), '<', 0.5, 'people above 10 ~ 25');
my $cases = 1.5 * 2 / 50 * (10 * 0.120 + 15 * 0.020 + 5 * 0.005) * exp(0.01 / 2);
cmp_ok(abs($r->{cases}{mean} - $cases) / $cases, '<', 0.03, 'excess cases = SF x dose summed');
# switching everyone to the clean well removes the exposure above 10
my $after = village_risk($tight, draws => 200, uses => { a => { c => 2 }, b => { c => 3 }, c => { c => 1 } });
cmp_ok($after->{over10}{mean}, '<', 1, 'after switching to the clean well');
done_testing;
