package Redspout::Fit;
# Fitting the field model to a survey.
#
# 1. A starting point from geostatistics: kit readings turned into rough
#    log values, a least-squares depth trend removed, the robust empirical
#    semivariogram of Cressie & Hawkins (1980) between wells of similar
#    depth, and a weighted-least-squares exponential variogram fit with
#    Cressie's (1985) weights N(h) / gamma(h)^2.
# 2. Maximum a posteriori hyperparameters: the EP approximation to the log
#    marginal likelihood plus weakly informative log-normal priors,
#    maximised by Nelder-Mead in log space (adaptive coefficients of Gao & Han 2012),
#    warm-starting EP from the previous site parameters.
# 3. A Laplace approximation: the finite-difference Hessian of the log
#    posterior at the mode gives standard errors of the log hyperparameters.
use v5.36;
use Exporter 'import';
our @EXPORT_OK = qw(variogram fit_variogram start_hyper log_prior fit_hyper
  nelder_mead laplace_se);
use Redspout::Model qw(posterior basis HYPER_NAMES);
use Redspout::Input qw(kit_intervals);
use Redspout::Linalg qw(chol_safe chol_solve);

# Weakly informative priors: log-normal (median, sd of log).
my %PRIOR = (
    sigma => [ 1.0, 0.8 ], lh => [ 300, 1.2 ], lz => [ 40, 1.0 ],
    tau   => [ 0.4, 0.8 ], sk => [ 0.3, 0.5 ],
);

sub log_prior ($h) {
    my $lp = 0;
    for my $k (HYPER_NAMES) {
        my ($med, $sd) = @{ $PRIOR{$k} };
        my $z = (log($h->{$k}) - log($med)) / $sd;
        $lp += -0.5 * $z * $z;
    }
    return $lp;
}

# Rough log-concentration per tested well (interval midpoints; open ends
# get a half-unit step beyond the boundary).
sub _rough ($wells, $levels) {
    my $iv = kit_intervals($levels);
    my @out;
    for my $w (@$wells) {
        next if $w->{test} eq 'none';
        my $v;
        if ($w->{test} eq 'kit') {
            my ($a, $b) = @{ $iv->[ $w->{level} ] };
            $v = !defined $a ? $b - 0.5 : !defined $b ? $a + 0.5 : ($a + $b) / 2;
        }
        elsif ($w->{test} eq 'spout') { $v = log(50) + ($w->{result} eq 'red' ? 0.5 : -0.5) }
        else { $v = log($w->{result}) - ($w->{censored} ? 0.5 : 0) }
        push @out, [ $w, $v ];
    }
    return \@out;
}

# Ordinary least squares of the rough values on the depth basis; returns
# residuals.
sub _detrend ($pts) {
    my $p = 3;
    my (@XtX, @Xty);
    for my $i (0 .. $p - 1) { $XtX[$i] = [ (0) x $p ]; $Xty[$i] = 0 }
    for my $q (@$pts) {
        my $h = basis($q->[0]{depth});
        for my $i (0 .. $p - 1) {
            $Xty[$i] += $h->[$i] * $q->[1];
            $XtX[$i][$_] += $h->[$i] * $h->[$_] for 0 .. $p - 1;
        }
    }
    $XtX[$_][$_] += 1e-6 for 0 .. $p - 1;
    my ($L) = chol_safe(\@XtX);
    my $b = chol_solve($L, \@Xty);
    return [ map { my $h = basis($_->[0]{depth}); [ $_->[0], $_->[1] - ($b->[0] * $h->[0] + $b->[1] * $h->[1] + $b->[2] * $h->[2]) ] } @$pts ];
}

# Robust (Cressie-Hawkins) semivariogram over horizontal distance, using
# pairs whose depths differ by at most $dz metres. Returns [h, gamma, N].
sub variogram ($wells, $levels, %o) {
    my $res = _detrend(_rough($wells, $levels));
    my $nb  = $o{bins} // 10;
    my $dzm = $o{dz}   // 15;
    my $max = 0;
    for my $i (0 .. $#$res) {
        for my $j (0 .. $i - 1) {
            my $d = _hd($res->[$i][0], $res->[$j][0]);
            $max = $d if $d > $max;
        }
    }
    return [] unless $max > 0;
    my $hmax = $max / 2;
    my (@s, @n, @hs);
    for my $i (0 .. $#$res) {
        for my $j (0 .. $i - 1) {
            my ($a, $b) = ($res->[$i], $res->[$j]);
            next if abs($a->[0]{depth} - $b->[0]{depth}) > $dzm;
            my $d = _hd($a->[0], $b->[0]);
            next if $d > $hmax || $d <= 0;
            my $k = int($d / $hmax * $nb);
            $k = $nb - 1 if $k >= $nb;
            $s[$k]  += sqrt abs($a->[1] - $b->[1]);
            $hs[$k] += $d;
            $n[$k]++;
        }
    }
    my @out;
    for my $k (0 .. $nb - 1) {
        next unless $n[$k] && $n[$k] >= 3;
        my $m = $s[$k] / $n[$k];
        my $g = 0.5 * $m**4 / (0.457 + 0.494 / $n[$k]);
        push @out, [ $hs[$k] / $n[$k], $g, $n[$k] ];
    }
    return \@out;
}

sub _hd ($p, $q) { return sqrt(($p->{x} - $q->{x})**2 + ($p->{y} - $q->{y})**2) }

# Weighted least squares fit of gamma(h) = c0 + c1 (1 - exp(-h/a)): for each
# trial range a, (c0, c1) solve a 2x2 weighted linear problem; weights are
# N / gamma_model^2, iterated twice (Cressie 1985).
sub fit_variogram ($vg) {
    return undef unless @$vg >= 3;  ## no critic (ProhibitExplicitReturnUndef) -- callers use it in list context
    my ($hmax) = sort { $b <=> $a } map { $_->[0] } @$vg;
    my $best;
    for my $step (0 .. 60) {
        my $a = $hmax * 0.02 * 1.08**$step;
        my @gm = map { $_->[1] } @$vg;
        my ($c0, $c1);
        for (1 .. 3) {
            my ($s00, $s01, $s11, $t0, $t1) = (0) x 5;
            for my $i (0 .. $#$vg) {
                my ($h, $g, $n) = @{ $vg->[$i] };
                my $w = $n / (($gm[$i] > 1e-6 ? $gm[$i] : 1e-6)**2);
                my $f = 1 - exp(-$h / $a);
                $s00 += $w;      $s01 += $w * $f; $s11 += $w * $f * $f;
                $t0  += $w * $g; $t1  += $w * $f * $g;
            }
            my $det = $s00 * $s11 - $s01 * $s01;
            last if abs($det) < 1e-300;
            $c0 = ($t0 * $s11 - $t1 * $s01) / $det;
            $c1 = ($s00 * $t1 - $s01 * $t0) / $det;
            $c0 = 0 if $c0 < 0;
            $c1 = 1e-3 if $c1 < 1e-3;
            @gm = map { $c0 + $c1 * (1 - exp(-$_->[0] / $a)) } @$vg;
        }
        next unless defined $c0;
        my $sse = 0;
        for my $i (0 .. $#$vg) {
            my $w = $vg->[$i][2] / ($gm[$i]**2);
            $sse += $w * ($vg->[$i][1] - $gm[$i])**2;
        }
        $best = { nugget => $c0, psill => $c1, range => $a, sse => $sse }
          if !$best || $sse < $best->{sse};
    }
    return $best;
}

sub start_hyper ($wells, $levels) {
    my $h  = Redspout::Model::default_hyper();
    my $vf = fit_variogram(variogram($wells, $levels));
    if ($vf) {
        $h->{sigma} = _clamp(sqrt($vf->{psill}), 0.2, 3);
        $h->{lh}    = _clamp($vf->{range}, 30, 5000);
        my $t2 = $vf->{nugget} - $h->{sk}**2;
        $h->{tau} = _clamp(sqrt($t2 > 0.01 ? $t2 : 0.01), 0.1, 1.5);
    }
    return ($h, $vf);
}

sub _clamp ($v, $lo, $hi) { return $v < $lo ? $lo : $v > $hi ? $hi : $v }

# Nelder-Mead minimiser with adaptive parameters for dimension d
# (Gao & Han 2012). Returns (xbest, fbest, evaluations).
sub nelder_mead ($f, $x0, %o) {
    my $d     = @$x0;
    my $step  = $o{step}  // 0.4;
    my $maxev = $o{max_evals} // 200;
    my $tol   = $o{tol}   // 1e-4;
    my ($al, $ga, $rh, $si) = (1, 1 + 2 / $d, 0.75 - 1 / (2 * $d), 1 - 1 / $d);
    my @S = ([@$x0]);
    for my $i (0 .. $d - 1) { my @x = @$x0; $x[$i] += $step; push @S, \@x }
    my @fv = map { $f->($_) } @S;
    my $ev = @fv;
    while ($ev < $maxev) {
        my @o = sort { $fv[$a] <=> $fv[$b] } 0 .. $d;
        @S = @S[@o];
        @fv = @fv[@o];
        last if abs($fv[-1] - $fv[0]) < $tol * (1 + abs $fv[0]);
        my @c = (0) x $d;
        for my $i (0 .. $d - 1) { $c[$_] += $S[$i][$_] / $d for 0 .. $d - 1 }
        my @xr = map { $c[$_] + $al * ($c[$_] - $S[-1][$_]) } 0 .. $d - 1;
        my $fr = $f->(\@xr); $ev++;
        if ($fr < $fv[0]) {
            my @xe = map { $c[$_] + $ga * ($xr[$_] - $c[$_]) } 0 .. $d - 1;
            my $fe = $f->(\@xe); $ev++;
            ($S[-1], $fv[-1]) = $fe < $fr ? (\@xe, $fe) : (\@xr, $fr);
        }
        elsif ($fr < $fv[-2]) { ($S[-1], $fv[-1]) = (\@xr, $fr) }
        else {
            my $out = $fr < $fv[-1];
            my @xc = map { $c[$_] + $rh * (($out ? $xr[$_] : $S[-1][$_]) - $c[$_]) } 0 .. $d - 1;
            my $fc = $f->(\@xc); $ev++;
            if ($fc < ($out ? $fr : $fv[-1])) { ($S[-1], $fv[-1]) = (\@xc, $fc) }
            else {
                for my $i (1 .. $d) {
                    $S[$i] = [ map { $S[0][$_] + $si * ($S[$i][$_] - $S[0][$_]) } 0 .. $d - 1 ];
                    $fv[$i] = $f->($S[$i]); $ev++;
                }
            }
        }
    }
    my ($b) = sort { $fv[$a] <=> $fv[$b] } 0 .. $d;
    return ($S[$b], $fv[$b], $ev);
}

# MAP hyperparameters. Options: fix => {name => 1}, max_evals, start.
sub fit_hyper ($wells, $levels, %o) {
    my ($h0, $vf) = $o{start} ? ($o{start}, undef) : start_hyper($wells, $levels);
    my @free = grep { !$o{fix}{$_} } HYPER_NAMES;
    my $warm;
    my $obj = sub ($u) {
        my %h = %$h0;
        for my $i (0 .. $#free) {
            my $k = $free[$i];
            my ($lo, $hi) = Redspout::Model::hyper_range($k);
            my $v = exp $u->[$i];
            return 1e30 if $v < $lo || $v > $hi;
            $h{$k} = $v;
        }
        my $post = eval { posterior($wells, \%h, $levels, warm => $warm, max_sweeps => 40, tol => 1e-4) };
        return 1e30 unless $post;
        $warm = { ttau => $post->{ep}{ttau}, tnu => $post->{ep}{tnu} };
        my $v = -($post->logZ + log_prior(\%h));
        return $v == $v ? $v : 1e30;
    };
    my ($u, $fv, $ev) = @free
      ? nelder_mead($obj, [ map { log $h0->{$_} } @free ], max_evals => $o{max_evals} // 160)
      : ([], $obj->([]), 1);
    my %h = %$h0;
    $h{ $free[$_] } = exp $u->[$_] for 0 .. $#free;
    my $post = posterior($wells, \%h, $levels);
    return { hyper => \%h, logpost => -$fv, evals => $ev, start => $h0,
        variogram => $vf, post => $post, free => \@free, objective => $obj, u => $u };
}

# Laplace standard errors of the free log-hyperparameters: invert the
# central-difference Hessian of the negative log posterior at the mode.
sub laplace_se ($fit, %o) {
    my $f  = $fit->{objective};
    my $u  = $fit->{u};
    my $d  = @$u;
    my $e  = $o{step} // 0.05;
    my $f0 = $f->($u);
    my @H;
    for my $i (0 .. $d - 1) {
        for my $j (0 .. $i) {
            my $v;
            if ($i == $j) {
                my @p = @$u; $p[$i] += $e;
                my @m = @$u; $m[$i] -= $e;
                $v = ($f->(\@p) - 2 * $f0 + $f->(\@m)) / ($e * $e);
            }
            else {
                my @pp = @$u; $pp[$i] += $e; $pp[$j] += $e;
                my @pm = @$u; $pm[$i] += $e; $pm[$j] -= $e;
                my @mp = @$u; $mp[$i] -= $e; $mp[$j] += $e;
                my @mm = @$u; $mm[$i] -= $e; $mm[$j] -= $e;
                $v = ($f->(\@pp) - $f->(\@pm) - $f->(\@mp) + $f->(\@mm)) / (4 * $e * $e);
            }
            $H[$i][$j] = $H[$j][$i] = $v;
        }
    }
    my ($L) = eval { chol_safe(\@H) };
    return undef unless $L;  ## no critic (ProhibitExplicitReturnUndef) -- callers use it in list context
    my %se;
    for my $i (0 .. $d - 1) {
        my @ei = (0) x $d; $ei[$i] = 1;
        my $col = chol_solve($L, \@ei);
        $se{ $fit->{free}[$i] } = sqrt($col->[$i] > 0 ? $col->[$i] : 0);
    }
    return \%se;
}

1;
