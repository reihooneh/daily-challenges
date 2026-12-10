package Redspout::Drill;
# Where, and how deep, to sink a new community well.
#
# depth_profile: the predictive distribution of ln As at one spot for every
#   candidate depth, giving P(As <= T) with depth.
# recommend_depth: the shallowest depth at which P(As <= T) reaches the
#   target (drilling cost grows with depth, so shallower is better).
# site_well: scans a grid of candidate sites; at each it takes the
#   recommended depth, then fills the new well's capacity with the nearby
#   households that gain most (their expected concentration now minus the
#   new well's, less a walking penalty) and keeps the site with the largest
#   expected benefit, an exact search over the grid.
use v5.36;
use Exporter 'import';
our @EXPORT_OK = qw(depth_profile recommend_depth site_well);
use Redspout::Normal qw(Phi);

sub depth_profile ($post, $x, $y, %o) {
    my $T  = $o{threshold} // 50;
    my @ds = @{ $o{depths} // [ map { 10 * $_ } 1 .. 30 ] };
    my @out;
    for my $d (@ds) {
        my ($m, $v) = $post->predict({ x => $x, y => $y, depth => $d });
        my $sd = sqrt $v;
        push @out, { depth => $d, m => $m, v => $v,
            p_safe => Phi((log($T) - $m) / $sd),
            p_safe10 => Phi((log(10) - $m) / $sd),
            median => exp($m), lo => exp($m - 1.6449 * $sd), hi => exp($m + 1.6449 * $sd) };
    }
    return \@out;
}

sub recommend_depth ($profile, $target) {
    for my $r (@$profile) { return $r if $r->{p_safe} >= $target }
    return undef;  ## no critic (ProhibitExplicitReturnUndef) -- callers use it in list context
}

# Options: cell (grid spacing m, default 50), walk (150), capacity (households,
# default 40), lambda (ug/L per 100 m, default 10), target (0.9), threshold.
sub site_well ($post, $pred, %o) {
    my $wells = $post->{wells};
    my $cell  = $o{cell}     // 50;
    my $D     = $o{walk}     // 150;
    my $cap   = $o{capacity} // 40;
    my $lam   = ($o{lambda}  // 10) / 100;
    my $tgt   = $o{target}   // 0.9;
    my ($x0, $x1, $y0, $y1) = (9**9**9, -9**9**9, 9**9**9, -9**9**9);
    for (@$wells) {
        $x0 = $_->{x} if $_->{x} < $x0; $x1 = $_->{x} if $_->{x} > $x1;
        $y0 = $_->{y} if $_->{y} < $y0; $y1 = $_->{y} if $_->{y} > $y1;
    }
    my $nx = int(($x1 - $x0) / $cell) + 1;
    my $ny = int(($y1 - $y0) / $cell) + 1;
    die "site search grid too large (raise --cell)\n" if $nx * $ny > 2500;
    my @E = map { [ $_, exp($pred->{$_}[0] + $pred->{$_}[1] / 2) ] } grep { $_->{users} } @$wells;
    my $best;
    for my $ix (0 .. $nx - 1) {
        for my $iy (0 .. $ny - 1) {
            my ($x, $y) = ($x0 + $ix * $cell, $y0 + $iy * $cell);
            my @near = grep { $_->[2] <= $D } map { [ @$_, sqrt(($_->[0]{x} - $x)**2 + ($_->[0]{y} - $y)**2) ] } @E;
            next unless @near;
            # optimistic bound: even an arsenic-free well cannot beat this
            my $ub = _fill([ map { [ $_->[0]{users}, $_->[1] - $lam * $_->[2] ] } @near ], $cap);
            next if $best && $ub <= $best->{benefit};
            my $prof = depth_profile($post, $x, $y, %o, depths => $o{depths} // [ map { 10 * $_ } 1 .. 30 ]);
            my $rec  = recommend_depth($prof, $tgt) or next;
            my $En   = exp($rec->{m} + $rec->{v} / 2);
            my @g    = map { [ $_->[0]{users}, $_->[1] - $En - $lam * $_->[2], $_->[0] ] } @near;
            my $ben  = _fill(\@g, $cap);
            next unless $ben > 0;
            if (!$best || $ben > $best->{benefit}) {
                my @served = grep { $_->[1] > 0 } sort { $b->[1] <=> $a->[1] } @g;
                $best = { x => $x, y => $y, depth => $rec->{depth}, p_safe => $rec->{p_safe},
                    e_new => $En, benefit => $ben, served => \@served, profile => $prof };
            }
        }
    }
    return $best;
}

# Fractional-knapsack fill of a well's capacity by per-household gain; for
# whole households with equal weight per household this greedy is exact.
sub _fill ($g, $cap) {
    my $room = $cap;
    my $tot  = 0;
    for my $x (sort { $b->[1] <=> $a->[1] } @$g) {
        last if $room <= 0 || $x->[1] <= 0;
        my $take = $x->[0] < $room ? $x->[0] : $room;
        $tot  += $take * $x->[1];
        $room -= $take;
    }
    return $tot;
}

1;
