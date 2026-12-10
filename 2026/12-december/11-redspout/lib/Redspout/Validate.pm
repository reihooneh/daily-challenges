package Redspout::Validate;
# Simulation study on synthetic villages with a known truth.
#
#  1. Calibration at untested wells: Brier score, log loss, expected
#     calibration error, ROC AUC and 90% interval coverage of the EP model,
#     against two baselines: the "3 nearest tested neighbours of the same
#     depth class" vote that field teams use, and kriging the kit readings as
#     if they were exact numbers (the plug-in shortcut).
#  2. Test planning: realised decision loss after 10 kit tests chosen by
#     value of information, at random, by largest variance, and by largest
#     users * p * (1 - p).
#  3. Switching: the true mean concentration households drink, and how many
#     drink above 50 ug/L, before and after the switching plan.
use v5.36;
use Exporter 'import';
our @EXPORT_OK = qw(run_validation calibration_metrics auc);
use Redspout::Synth qw(make_village kit_reading TRUE_HYPER);
use Redspout::Model qw(posterior);
use Redspout::Fit qw(fit_hyper);
use Redspout::Plan qw(plan_tests plan_state);
use Redspout::Switch qw(plan_switch);
use Redspout::Input qw(kit_intervals);
use Redspout::Normal qw(Phi);
use Redspout::Rng;

sub auc ($p, $y) {
    my @i = sort { $p->[$a] <=> $p->[$b] } 0 .. $#$p;
    my ($rank, $sp, $np, $nn) = (0, 0, 0, 0);
    my $k = 0;
    while ($k < @i) {    # average ranks over ties
        my $j = $k;
        $j++ while $j + 1 < @i && $p->[ $i[ $j + 1 ] ] == $p->[ $i[$k] ];
        my $r = ($k + $j) / 2 + 1;
        for my $t ($k .. $j) {
            if ($y->[ $i[$t] ]) { $sp += $r; $np++ } else { $nn++ }
        }
        $k = $j + 1;
    }
    return undef unless $np && $nn;  ## no critic (ProhibitExplicitReturnUndef) -- callers use it in list context
    return ($sp - $np * ($np + 1) / 2) / ($np * $nn);
}

sub calibration_metrics ($p, $y) {
    my $n = @$p;
    my ($brier, $ll) = (0, 0);
    my (@bs, @bp, @by);
    for my $i (0 .. $n - 1) {
        my $q = $p->[$i];
        $brier += ($q - $y->[$i])**2 / $n;
        my $qc = $q < 1e-6 ? 1e-6 : $q > 1 - 1e-6 ? 1 - 1e-6 : $q;
        $ll -= ($y->[$i] ? log $qc : log(1 - $qc)) / $n;
        my $bin = int($q * 10);
        $bin = 9 if $bin > 9;
        $bs[$bin]++;
        $bp[$bin] += $q;
        $by[$bin] += $y->[$i];
    }
    my $ece = 0;
    my @rel;
    for my $bin (0 .. 9) {
        next unless $bs[$bin];
        $ece += $bs[$bin] / $n * abs($bp[$bin] / $bs[$bin] - $by[$bin] / $bs[$bin]);
        push @rel, [ $bin / 10, ($bin + 1) / 10, $bs[$bin], $bp[$bin] / $bs[$bin], $by[$bin] / $bs[$bin] ];
    }
    return { brier => $brier, logloss => $ll, ece => $ece, auc => auc($p, $y), reliability => \@rel, n => $n };
}

sub _knn_vote ($w, $tested, $levels) {
    my $deep = $w->{depth} >= 100;
    my @c = sort { $a->[1] <=> $b->[1] }
      map { [ $_, ($_->{x} - $w->{x})**2 + ($_->{y} - $w->{y})**2 ] }
      grep { ($_->{depth} >= 100) == $deep } @$tested;
    @c = @c[ 0 .. 2 ] if @c > 3;
    return 0.5 unless @c;
    my $up = grep { _reading($_->[0]) > 50 } @c;
    return $up / @c;
}

sub _reading ($w) { return $w->{test} eq 'spout' ? ($w->{result} eq 'red' ? 100 : 0) : $w->{result} }

# Kriging the readings as exact numbers: each kit level's midpoint (or a lab
# value) becomes a Gaussian observation with the kit's noise.
sub _plugin_post ($wells, $hp, $levels) {
    my $post = posterior($wells, $hp, $levels);
    my $iv   = kit_intervals($levels);
    my @sites;
    for my $s (@{ $post->{sites} }) {
        if ($s->{type} eq 'gauss') { push @sites, $s; next }
        my ($a, $b) = ($s->{a}, $s->{b});
        my $mid = !defined $a ? $b - 0.5 : !defined $b ? $a + 0.5 : ($a + $b) / 2;
        push @sites, { type => 'gauss', y => $mid, s => $s->{s} };
    }
    my $st = Redspout::EP::ep_run($post->{K}, \@sites);
    my %p2 = %$post;
    $p2{ep} = $st;
    return bless \%p2, ref $post;
}

# Options: villages (8), n (wells per village, 120), seed, fit (1 = fit
# hyperparameters per village, 0 = use the true ones), k (tests, 10),
# progress (callback).
sub run_validation (%o) {
    my $R      = $o{villages} // 8;
    my $n      = $o{n} // 120;
    my $seed0  = $o{seed} // 1;
    my $k      = $o{k} // 10;
    my $levels = [ 0, 10, 25, 50, 100, 250, 500 ];
    my $lt     = log 50;
    my $cost   = 0.2;
    my $cut    = $cost / (1 + $cost);
    my %P = (ep => [], knn => [], plug => []);
    my @Y;
    my ($cov90, $ncov) = (0, 0);
    my %loss  = map { ($_ => []) } qw(none voi random maxvar heuristic);
    my %sw    = (before => [], after => [], over_before => [], over_after => []);
    my @hyp;
    for my $r (1 .. $R) {
        my $seed = $seed0 * 1000 + $r;
        my $v    = make_village(seed => $seed, n => $n, spout => $o{spout});
        my $hp   = TRUE_HYPER;
        if ($o{fit} // 1) {
            my $f = fit_hyper($v, $levels, max_evals => $o{max_evals} // 120);
            $hp = $f->{hyper};
        }
        push @hyp, $hp;
        my $post   = posterior($v, $hp, $levels);
        my $plug   = _plugin_post($v, $hp, $levels);
        my @tested = grep { $_->{test} ne 'none' } @$v;
        for my $w (grep { $_->{test} eq 'none' } @$v) {
            my ($m, $s2) = $post->predict($w);
            my $sd = sqrt $s2;
            push @{ $P{ep} }, 1 - Phi(($lt - $m) / $sd);
            my ($mp, $vp) = $plug->predict($w);
            push @{ $P{plug} }, 1 - Phi(($lt - $mp) / sqrt $vp);
            push @{ $P{knn} }, _knn_vote($w, \@tested, $levels);
            push @Y, $w->{true_ln} > $lt ? 1 : 0;
            $cov90++ if abs($w->{true_ln} - $m) <= 1.6449 * $sd;
            $ncov++;
        }
        # --- test planning ---
        my $st   = plan_state($post);
        my $rng  = Redspout::Rng->new($seed + 77);
        my @cand = @{ $st->{cand} };
        my %pick;
        $pick{voi} = [ map { $_->{idx} } @{ plan_tests($post, k => $k, state => $st, cost => $cost)->{picks} } ];
        $pick{random} = [ (Redspout::Rng->new($seed + 5)->shuffle(@cand))[ 0 .. ($k < @cand ? $k : @cand) - 1 ] ];
        my @byv = sort { $st->{C}[$b][$b] <=> $st->{C}[$a][$a] } @cand;
        $pick{maxvar} = [ @byv[ 0 .. ($k < @byv ? $k : @byv) - 1 ] ];
        my @byh = sort { _h($st, $b, $lt) <=> _h($st, $a, $lt) } @cand;
        $pick{heuristic} = [ @byh[ 0 .. ($k < @byh ? $k : @byh) - 1 ] ];
        $pick{none} = [];
        # the same kit noise realisation for a well, whichever strategy picks it
        my %reading = map { ($_ => kit_reading($rng, $st->{A}[$_]{true_ln}, $levels, TRUE_HYPER->{sk})) } @cand;
        for my $s (keys %pick) {
            my @v2 = map { {%$_} } @$v;
            my %byid = map { ($_->{id} => $_) } @v2;
            for my $c (@{ $pick{$s} }) {
                my $w = $byid{ $st->{A}[$c]{id} };
                @$w{qw(test result level)} = ('kit', $levels->[ $reading{$c} ], $reading{$c});
            }
            my $p2 = posterior(\@v2, $hp, $levels);
            my $L  = 0;
            for my $w (@v2) {
                next unless $w->{users};
                my ($m, $s2) = $p2->predict($w);
                my $p = 1 - Phi(($lt - $m) / sqrt $s2);
                my $unsafe = $w->{true_ln} > $lt;
                $L += $w->{users} * ($p > $cut ? ($unsafe ? 0 : $cost) : ($unsafe ? 1 : 0));
            }
            push @{ $loss{$s} }, $L;
        }
        # --- switching, judged against the truth ---
        my %pred = map { my ($m, $s2) = $post->predict($_); ($_ => [ $m, $s2 ]) } @$v;
        my $plan = plan_switch($v, \%pred);
        my %byid = map { ($_->{id} => $_) } @$v;
        my ($hb, $ha, $ob, $oa, $H) = (0, 0, 0, 0, 0);
        for my $from (keys %{ $plan->{uses} }) {
            for my $to (keys %{ $plan->{uses}{$from} }) {
                my $hh = $plan->{uses}{$from}{$to};
                my ($cb, $ca) = (exp $byid{$from}{true_ln}, exp $byid{$to}{true_ln});
                $hb += $hh * $cb; $ha += $hh * $ca; $H += $hh;
                $ob += $hh if $cb > 50;
                $oa += $hh if $ca > 50;
            }
        }
        push @{ $sw{before} }, $hb / $H;
        push @{ $sw{after} },  $ha / $H;
        push @{ $sw{over_before} }, $ob / $H;
        push @{ $sw{over_after} },  $oa / $H;
        $o{progress}->($r, $R) if $o{progress};
    }
    my %cal = map { ($_ => calibration_metrics($P{$_}, \@Y)) } keys %P;
    my %ls  = map { ($_ => _ms($loss{$_})) } keys %loss;
    for my $s (keys %loss) {    # paired against doing no tests, village by village
        my @d = map { $loss{none}[$_] - $loss{$s}[$_] } 0 .. $#{ $loss{none} };
        $ls{$s}{saved} = _ms(\@d);
    }
    my %sws = map { ($_ => _ms($sw{$_})) } keys %sw;
    return { calibration => \%cal, coverage90 => $ncov ? $cov90 / $ncov : undef, n_untested => $ncov,
        loss => \%ls, switch => \%sws, villages => $R, hyper => \@hyp, k => $k };
}

sub _h ($st, $c, $lt) {
    my $p = 1 - Phi(($lt - $st->{m}[$c]) / sqrt $st->{C}[$c][$c]);
    return ($st->{A}[$c]{users} || 0.5) * $p * (1 - $p);
}

sub _ms ($v) {
    my $n = @$v;
    my $m = 0;
    $m += $_ / $n for @$v;
    my $s = 0;
    $s += ($_ - $m)**2 for @$v;
    return { mean => $m, se => $n > 1 ? sqrt($s / ($n - 1) / $n) : 0, n => $n };
}

1;
