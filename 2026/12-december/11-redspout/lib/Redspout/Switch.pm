package Redspout::Switch;
# Who should fetch water from which well?
#
# Every household drinks from one well. Moving to a neighbour's well cuts
# its expected arsenic intake but costs walking, and a well can take only so
# many extra households before its owner (or its pump) says no. Expected
# dose is linear in concentration, so the risk-neutral plan minimises
#
#   sum over households of  E[As at the well they use] + lambda * extra metres
#
# subject to walking at most D metres and each receiving well taking at most
# its capacity. That is a minimum-cost flow (Ahuja, Magnanti & Orlin 1993,
# ch. 9): source -> each well's household group -> (stay | a neighbour) ->
# sink, solved by successive shortest paths with Johnson potentials and a
# binary-heap Dijkstra. Integral capacities give an integral optimum.
use v5.36;
use Exporter 'import';
our @EXPORT_OK = qw(min_cost_flow plan_switch);
use Redspout::Normal ();

# Graph: n nodes, edges [from, to, cap, cost]. Returns (flow, cost, \@flow_on_edge).
sub min_cost_flow ($n, $edges, $s, $t, $want = 9**9**9) {
    my (@to, @cap, @cost, @adj);
    for my $e (@$edges) {
        my ($u, $v, $c, $w) = @$e;
        die "min_cost_flow: negative cost\n" if $w < 0;
        push @{ $adj[$u] }, scalar @to; push @to, $v; push @cap, $c; push @cost, $w;
        push @{ $adj[$v] }, scalar @to; push @to, $u; push @cap, 0;  push @cost, -$w;
    }
    my @pot = (0) x $n;
    my ($flow, $tc) = (0, 0);
    while ($flow < $want) {
        my @dist = (9**9**9) x $n;
        my @pe   = (-1) x $n;
        $dist[$s] = 0;
        my @heap = ([ 0, $s ]);
        while (@heap) {
            my ($d, $u) = @{ _pop(\@heap) };
            next if $d > $dist[$u] + 1e-12;
            for my $e (@{ $adj[$u] // [] }) {
                next unless $cap[$e] > 0;
                my $v  = $to[$e];
                my $nd = $d + $cost[$e] + $pot[$u] - $pot[$v];
                if ($nd < $dist[$v] - 1e-12) {
                    $dist[$v] = $nd;
                    $pe[$v]   = $e;
                    _push(\@heap, [ $nd, $v ]);
                }
            }
        }
        last if $dist[$t] == 9**9**9;
        for my $v (0 .. $n - 1) { $pot[$v] += $dist[$v] if $dist[$v] < 9**9**9 }
        my $aug = $want - $flow;
        for (my $v = $t; $v != $s; $v = $to[ $pe[$v] ^ 1 ]) {
            $aug = $cap[ $pe[$v] ] if $cap[ $pe[$v] ] < $aug;
        }
        for (my $v = $t; $v != $s; $v = $to[ $pe[$v] ^ 1 ]) {
            $cap[ $pe[$v] ] -= $aug;
            $cap[ $pe[$v] ^ 1 ] += $aug;
            $tc += $aug * $cost[ $pe[$v] ];
        }
        $flow += $aug;
    }
    my @f = map { $cap[ 2 * $_ + 1 ] } 0 .. $#$edges;
    return ($flow, $tc, \@f);
}

sub _push ($h, $x) {
    push @$h, $x;
    my $i = $#$h;
    while ($i > 0) {
        my $p = ($i - 1) >> 1;
        last if $h->[$p][0] <= $h->[$i][0];
        @$h[ $p, $i ] = @$h[ $i, $p ];
        $i = $p;
    }
    return;
}

sub _pop ($h) {
    my $top  = $h->[0];
    my $tail = pop @$h;
    return $top unless @$h;
    $h->[0] = $tail;
    my $i = 0;
    my $n = @$h;
    while (1) {
        my ($l, $r) = (2 * $i + 1, 2 * $i + 2);
        my $m = $i;
        $m = $l if $l < $n && $h->[$l][0] < $h->[$m][0];
        $m = $r if $r < $n && $h->[$r][0] < $h->[$m][0];
        last if $m == $i;
        @$h[ $m, $i ] = @$h[ $i, $m ];
        $i = $m;
    }
    return $top;
}

# Only households whose well is more likely than move_p (default 1/6, the
# Bayes cut-off for a false-alarm cost of 0.2) to be unsafe are offered a
# move; everyone else stays put.
# Options: walk (max metres, default 150), capacity (extra households a well
# may take, default 20), lambda (ug/L per 100 m walked, default 10),
# safe_p (a well may receive only if P(As > T) <= safe_p, default 0.1),
# threshold T (default 50). $pred->{$well} = [m, v].
sub plan_switch ($wells, $pred, %o) {
    my $D    = $o{walk}     // 150;
    my $cap  = $o{capacity} // 20;
    my $lam  = ($o{lambda}  // 10) / 100;
    my $sp   = $o{safe_p}   // 0.1;
    my $mp   = $o{move_p}   // 1 / 6;
    my $lt   = log($o{threshold} // 50);
    my @W    = @$wells;
    my $n    = @W;
    my @E    = map { exp($pred->{$_}[0] + $pred->{$_}[1] / 2) } @W;
    my @p    = map { 1 - Redspout::Normal::Phi(($lt - $pred->{$_}[0]) / sqrt $pred->{$_}[1]) } @W;
    my @recv = grep { $p[$_] <= $sp } 0 .. $n - 1;
    # nodes: 0 source, 1 sink, 2+i group i, 2+n+j receiver slot of well j
    my ($S, $T) = (0, 1);
    my (@edges, @meta);
    my $total = 0;
    for my $i (0 .. $n - 1) {
        next unless $W[$i]{users};
        $total += $W[$i]{users};
        push @edges, [ $S, 2 + $i, $W[$i]{users}, 0 ];
        push @meta, undef;
        push @edges, [ 2 + $i, $T, $W[$i]{users}, $E[$i] ];
        push @meta, [ 'stay', $i, $i ];
        next if $p[$i] <= $mp;    # households on a likely-safe well stay put
        for my $j (@recv) {
            next if $j == $i || $E[$j] >= $E[$i];
            my $d = sqrt(($W[$i]{x} - $W[$j]{x})**2 + ($W[$i]{y} - $W[$j]{y})**2);
            next if $d > $D;
            push @edges, [ 2 + $i, 2 + $n + $j, $W[$i]{users}, $E[$j] + $lam * $d ];
            push @meta, [ 'move', $i, $j, $d ];
        }
    }
    for my $j (@recv) {
        push @edges, [ 2 + $n + $j, $T, $cap, 0 ];
        push @meta, undef;
    }
    my ($flow, $cost, $f) = min_cost_flow(2 + 2 * $n, \@edges, $S, $T, $total);
    my (@moves, $before, $after);
    ($before, $after) = (0, 0);
    my %intake;
    for my $e (0 .. $#edges) {
        next unless $meta[$e] && $f->[$e] > 0;
        my ($kind, $i, $j, $d) = @{ $meta[$e] };
        $before += $f->[$e] * $E[$i];
        $after  += $f->[$e] * $E[$j];
        $intake{ $W[$i]{id} }{ $W[$j]{id} } += $f->[$e];
        push @moves, { from => $W[$i], to => $W[$j], households => $f->[$e], metres => $d,
            e_from => $E[$i], e_to => $E[$j], p_from => $p[$i], p_to => $p[$j] }
          if $kind eq 'move';
    }
    @moves = sort { ($b->{e_from} - $b->{e_to}) * $b->{households} <=> ($a->{e_from} - $a->{e_to}) * $a->{households} } @moves;
    return { moves => \@moves, households => $total, objective => $cost,
        mean_before => $total ? $before / $total : 0, mean_after => $total ? $after / $total : 0,
        uses => \%intake, receivers => scalar @recv };
}

1;
