package Redspout::Plan;
# Which untested wells should the next kit tests go to?
#
# Decision model (Raiffa & Schlaifer 1961; preposterior analysis): after the
# tests, each well is labelled safe or unsafe. Labelling an unsafe well safe
# costs its households 1 (they keep drinking arsenic); labelling a safe well
# unsafe costs c < 1 (they walk further for no reason). With p = P(As > T),
# the Bayes loss of a well is users * min(p, c (1 - p)).
#
# The value of a test is the expected drop in total Bayes loss across ALL
# wells: a reading at one well also moves its neighbours through the
# posterior covariance.
#   - exact_value: one test, exactly, summing over the kit's finite set of
#     colour-chart outcomes (each outcome's posterior by moment matching,
#     the same projection EP uses).
#   - plan: a batch of k tests chosen greedily under a Gaussian preposterior
#     (each test acts like a Gaussian reading whose precision gives the same
#     expected posterior variance; the predictive mean then spreads by the
#     variance it loses, by the law of total variance), integrated with
#     Gauss-Hermite quadrature.
#   - exact_batch_value: the exact value of a small batch by enumerating
#     every combination of outcomes, used to check the greedy batch against
#     brute force.
use v5.36;
use Exporter 'import';
our @EXPORT_OK = qw(plan_tests exact_value exact_batch_value plan_state bayes_loss);
use Redspout::Normal qw(Phi interval_moments gauss_hermite);
use Redspout::Input qw(kit_intervals);

sub bayes_loss ($users, $m, $v, $lt, $c) {
    my $p = 1 - Phi(($lt - $m) / sqrt $v);
    my $q = $c * (1 - $p);
    return $users * ($p < $q ? $p : $q);
}

# Joint state over the wells that matter: those with users, plus candidates.
sub plan_state ($post, %o) {
    my $wells = $post->{wells};
    my @cand  = grep { $_->{test} eq 'none' || ($o{retest} && $_->{test} eq 'kit') } @$wells;
    my %isc   = map { ($_ => 1) } @cand;
    my @A     = grep { $_->{users} > 0 || $isc{$_} } @$wells;
    die "too many wells for test planning (max 450 with users or untested)\n" if @A > 450;
    my ($m, $C) = $post->joint(\@A);
    my %ix;
    $ix{ $A[$_] } = $_ for 0 .. $#A;
    return { A => \@A, m => $m, C => $C, cand => [ map { $ix{$_} } @cand ],
        iv => kit_intervals($post->{levels}), sk => $post->{hp}{sk} };
}

sub _total_loss ($st, $m, $C, $lt, $c) {
    my $L = 0;
    my $A = $st->{A};
    for my $u (0 .. $#$A) {
        next unless $A->[$u]{users};
        $L += bayes_loss($A->[$u]{users}, $m->[$u], $C->[$u][$u], $lt, $c);
    }
    return $L;
}

# Outcomes of a kit test at index $i of a joint state: list of
# [prob, posterior mean, posterior var] of f_i.
sub _outcomes ($st, $mi, $vi) {
    my @out;
    for my $iv (@{ $st->{iv} }) {
        my ($logZ, $al, $d2) = interval_moments($mi, $vi, $iv->[0], $iv->[1], $st->{sk});
        my $p = exp $logZ;
        next if $p < 1e-12;
        my $vh = $vi + $vi * $vi * $d2;
        $vh = 1e-12 if $vh < 1e-12;
        push @out, [ $p, $mi + $vi * $al, $vh ];
    }
    return \@out;
}

# Exact expected loss reduction of one kit test at state index $c.
sub exact_value ($st, $c, %o) {
    my $lt = log($o{threshold} // 50);
    my $cc = $o{cost} // 0.2;
    my ($m, $C) = ($st->{m}, $st->{C});
    my $L0 = _total_loss($st, $m, $C, $lt, $cc);
    my $vc = $C->[$c][$c];
    my $E  = 0;
    my $A  = $st->{A};
    for my $o (@{ _outcomes($st, $m->[$c], $vc) }) {
        my ($p, $mh, $vh) = @$o;
        my $Lj = 0;
        for my $u (0 .. $#$A) {
            next unless $A->[$u]{users};
            my $b  = $C->[$u][$c] / $vc;
            my $mu = $m->[$u] + $b * ($mh - $m->[$c]);
            my $vu = $C->[$u][$u] - $b * $b * ($vc - $vh);
            $vu = 1e-12 if $vu < 1e-12;
            $Lj += bayes_loss($A->[$u]{users}, $mu, $vu, $lt, $cc);
        }
        $E += $p * $Lj;
    }
    return $L0 - $E;
}

# Exact expected loss reduction of a batch (list of state indices) by
# enumerating every combination of outcomes with sequential moment matching.
sub exact_batch_value ($st, $batch, %o) {
    my $lt = log($o{threshold} // 50);
    my $cc = $o{cost} // 0.2;
    die "exact batch value is limited to 4 tests\n" if @$batch > 4;
    my $L0 = _total_loss($st, $st->{m}, $st->{C}, $lt, $cc);
    my $rec;
    $rec = sub ($m, $C, $k) {
        return _total_loss($st, $m, $C, $lt, $cc) if $k == @$batch;
        my $c  = $batch->[$k];
        my $vc = $C->[$c][$c];
        my $E  = 0;
        my $n  = @$m;
        for my $o (@{ _outcomes($st, $m->[$c], $vc) }) {
            my ($p, $mh, $vh) = @$o;
            my @col = map { $C->[$_][$c] } 0 .. $n - 1;
            my $sh  = ($vc - $vh) / ($vc * $vc);
            my @m2  = map { $m->[$_] + $col[$_] / $vc * ($mh - $m->[$c]) } 0 .. $n - 1;
            my @C2  = map { my $i = $_; my $ci = $col[$i] * $sh; [ map { $C->[$i][$_] - $ci * $col[$_] } 0 .. $n - 1 ] } 0 .. $n - 1;
            $E += $p * $rec->(\@m2, \@C2, $k + 1);
        }
        return $E;
    };
    my $v = $L0 - $rec->($st->{m}, $st->{C}, 0);
    undef $rec;
    return $v;
}

# Greedy batch under the Gaussian preposterior. Returns picks with
# their marginal and exact single-test values.
sub plan_tests ($post, %o) {
    my $k  = $o{k} // 10;
    my $lt = log($o{threshold} // 50);
    my $cc = $o{cost} // 0.2;
    my $st = $o{state} // plan_state($post, %o);
    my ($m, $C0) = ($st->{m}, $st->{C});
    my $A  = $st->{A};
    my $n  = @$A;
    my @C  = map { [@$_] } @$C0;
    my @v0 = map { $C0->[$_][$_] } 0 .. $n - 1;
    my ($X, $W) = gauss_hermite($o{gh} // 16);
    my @users = map { $_->{users} } @$A;
    # expected-loss of well u given its current posterior variance s2 and
    # preposterior spread d2 of its mean
    my $eloss = sub ($u, $s2, $d2) {
        return 0 unless $users[$u];
        return bayes_loss($users[$u], $m->[$u], $s2, $lt, $cc) if $d2 < 1e-14;
        my $sd = sqrt $d2;
        my $e  = 0;
        $e += $W->[$_] * bayes_loss($users[$u], $m->[$u] + $sd * $X->[$_], $s2, $lt, $cc) for 0 .. $#$X;
        return $e;
    };
    # effective Gaussian noise of a kit test at each candidate
    my %r;
    for my $c (@{ $st->{cand} }) {
        my $outs = _outcomes($st, $m->[$c], $v0[$c]);
        my $ev   = 0;
        $ev += $_->[0] * $_->[2] for @$outs;
        my $tau = 1 / $ev - 1 / $v0[$c];
        $r{$c} = $tau > 1e-9 ? 1 / $tau : 1e9;
    }
    my @cur = map { $eloss->($_, $v0[$_], 0) } 0 .. $n - 1;
    my $L0  = 0;
    $L0 += $_ for @cur;
    my (%used, @picks);
    my $total = 0;
    for my $step (1 .. $k) {
        my ($best, $bv, $bnew);
        for my $c (@{ $st->{cand} }) {
            next if $used{$c};
            my $den = $C[$c][$c] + $r{$c};
            my ($gain, @new) = (0);
            for my $u (0 .. $n - 1) {
                next unless $users[$u];
                my $cu = $C[$u][$c];
                next if abs($cu) < 1e-12;
                my $s2 = $C[$u][$u] - $cu * $cu / $den;
                my $e  = $eloss->($u, $s2, $v0[$u] - $s2);
                $gain += $cur[$u] - $e;
                push @new, [ $u, $e ];
            }
            ($best, $bv, $bnew) = ($c, $gain, \@new) if !defined $bv || $gain > $bv;
        }
        last unless defined $best;
        $used{$best} = 1;
        $cur[ $_->[0] ] = $_->[1] for @$bnew;
        my $den = $C[$best][$best] + $r{$best};
        my @col = map { $C[$_][$best] } 0 .. $n - 1;
        for my $i (0 .. $n - 1) {
            my $ci = $col[$i] / $den;
            next unless $ci;
            my $row = $C[$i];
            $row->[$_] -= $ci * $col[$_] for 0 .. $n - 1;
        }
        $total += $bv;
        my $w = $A->[$best];
        push @picks, { well => $w, idx => $best, gain => $bv, cumulative => $total,
            p_exceed => 1 - Phi(($lt - $m->[$best]) / sqrt $v0[$best]),
            exact_single => exact_value($st, $best, threshold => exp($lt), cost => $cc) };
    }
    return { picks => \@picks, loss_before => $L0, state => $st };
}

1;
