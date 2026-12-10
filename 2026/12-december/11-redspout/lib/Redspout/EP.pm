package Redspout::EP;
# Expectation propagation for a Gaussian-process prior with censored
# (interval) and exact Gaussian observations.
#
# Sequential EP with rank-one covariance updates (Rasmussen & Williams 2006,
# Algorithm 3.5; Minka 2001), a fresh Cholesky-based recomputation after
# every sweep for numerical stability, and the EP approximation to the log
# marginal likelihood used for hyperparameter fitting (R&W eq. 3.65, in the
# numerically stable form of the GPML toolbox).
#
# A site is { type => 'interval', a => lo|undef, b => hi|undef, s => sd }
#        or { type => 'gauss', y => value, s => sd }.
use v5.36;
use Exporter 'import';
our @EXPORT_OK = qw(ep_run ep_predict ep_cross site_moments);
use Redspout::Linalg qw(chol_safe fwd_solve bwd_solve_t chol_solve dot);
use Redspout::Normal qw(interval_moments gauss_moments);

sub site_moments ($site, $mu, $v) {
    return gauss_moments($mu, $v, $site->{y}, $site->{s}) if $site->{type} eq 'gauss';
    return interval_moments($mu, $v, $site->{a}, $site->{b}, $site->{s});
}

# Posterior N(mu, Sigma) from site parameters, Sigma = K - V^T V with
# V = L^{-1} diag(sW) K, L = chol(I + sW K sW).
sub _posterior ($K, $tt, $tn, $want_full) {
    my $n  = @$K;
    my @sW = map { $_ > 0 ? sqrt $_ : 0 } @$tt;
    my @Bm;
    for my $i (0 .. $n - 1) {
        my $Ki = $K->[$i];
        my $si = $sW[$i];
        $Bm[$i] = [ map { ($i == $_ ? 1 : 0) + $si * $Ki->[$_] * $sW[$_] } 0 .. $n - 1 ];
    }
    my ($L) = chol_safe(\@Bm);
    my @V;    # columns of V: V[:,j] = L^{-1} (sW .* K[:,j])
    for my $j (0 .. $n - 1) {
        my $Kj = $K->[$j];
        $V[$j] = fwd_solve($L, [ map { $sW[$_] * $Kj->[$_] } 0 .. $n - 1 ]);
    }
    my (@Sig, @diag);
    if ($want_full) {
        for my $i (0 .. $n - 1) {
            my $Vi = $V[$i];
            my $Ki = $K->[$i];
            $Sig[$i] = [ map { $Ki->[$_] - dot($Vi, $V[$_]) } 0 .. $n - 1 ];
            $diag[$i] = $Sig[$i][$i];
        }
    }
    else {
        @diag = map { $K->[$_][$_] - dot($V[$_], $V[$_]) } 0 .. $n - 1;
    }
    # mu = Sigma tn = K tn - V^T (V tn)
    my @Ktn = map { dot($K->[$_], $tn) } 0 .. $n - 1;
    my @acc = (0) x $n;
    for my $j (0 .. $n - 1) {
        next unless $tn->[$j];
        my $Vj = $V[$j];
        $acc[$_] += $Vj->[$_] * $tn->[$j] for 0 .. $n - 1;
    }
    my @mu = map { $Ktn[$_] - dot($V[$_], \@acc) } 0 .. $n - 1;
    return { L => $L, sW => \@sW, Sig => \@Sig, diag => \@diag, mu => \@mu };
}

# Run EP. Options: max_sweeps (default 60), tol (1e-6), warm => {ttau, tnu}.
sub ep_run ($K, $sites, %o) {
    my $n = @$K;
    die "EP: kernel and sites differ in size\n" unless @$sites == $n;
    die "EP: no observations\n" unless $n;
    my $max = $o{max_sweeps} // 60;
    my $tol = $o{tol}        // 1e-6;
    my (@tt, @tn);
    if ($o{warm} && @{ $o{warm}{ttau} } == $n) {
        @tt = @{ $o{warm}{ttau} };
        @tn = @{ $o{warm}{tnu} };
    }
    else { @tt = (0) x $n; @tn = (0) x $n }
    my $P = _posterior($K, \@tt, \@tn, 1);
    my ($sweeps, $conv) = (0, 0);
    while ($sweeps < $max) {
        $sweeps++;
        my $Sig  = $P->{Sig};
        my $mu   = $P->{mu};
        my $maxd = 0;
        for my $i (0 .. $n - 1) {
            my $sii = $Sig->[$i][$i];
            my $tc  = 1 / $sii - $tt[$i];
            next unless $tc > 1e-12;
            my $nc = $mu->[$i] / $sii - $tn[$i];
            my ($m, $v) = ($nc / $tc, 1 / $tc);
            my (undef, $al, $d2) = site_moments($sites->[$i], $m, $v);
            my $den = 1 + $d2 * $v;
            $den = 1e-12 if $den < 1e-12;
            my $ntt = -$d2 / $den;
            $ntt = 0 if $ntt < 0;
            my $ntn = ($al - $m * $d2) / $den;
            my $dtt = $ntt - $tt[$i];
            my $dtn = $ntn - $tn[$i];
            my $ch  = abs($dtt) / (1 + abs $tt[$i]);
            my $c2  = abs($dtn) / (1 + abs $tn[$i]);
            $maxd = $ch if $ch > $maxd;
            $maxd = $c2 if $c2 > $maxd;
            $tt[$i] = $ntt;
            $tn[$i] = $ntn;
            next if $dtt == 0 && $dtn == 0;
            # rank-one update of Sigma and mu
            my @s    = map { $Sig->[$_][$i] } 0 .. $n - 1;
            my $d1   = 1 + $dtt * $sii;
            my $c    = $dtt / $d1;
            my $gain = ($dtn - $dtt * $mu->[$i]) / $d1;
            for my $p (0 .. $n - 1) {
                my $sp = $s[$p];
                $mu->[$p] += $gain * $sp;
                next unless $c && $sp;
                my $row = $Sig->[$p];
                my $k   = $c * $sp;
                $row->[$_] -= $k * $s[$_] for 0 .. $n - 1;
            }
        }
        if ($maxd < $tol) { $conv = 1; last }
        $P = _posterior($K, \@tt, \@tn, 1) if $sweeps % 4 == 0;    # wash out round-off
    }
    $P = _posterior($K, \@tt, \@tn, 0);
    # log marginal likelihood from the final posterior's cavities
    my ($mu, $dg) = ($P->{mu}, $P->{diag});
    my ($sumlZ, $t2, $t3, $t4) = (0, 0, 0, 0);
    for my $i (0 .. $n - 1) {
        my $taun = 1 / $dg->[$i] - $tt[$i];
        $taun = 1e-12 if $taun < 1e-12;
        my $nun = $mu->[$i] / $dg->[$i] - $tn[$i];
        my ($lz) = site_moments($sites->[$i], $nun / $taun, 1 / $taun);
        $sumlZ += $lz;
        $t2 += $nun * ($tt[$i] / $taun * $nun - 2 * $tn[$i]) / ($tt[$i] + $taun);
        $t3 += $tn[$i]**2 / ($taun + $tt[$i]);
        $t4 += log(1 + $tt[$i] / $taun);
    }
    my $sumlogL = 0;
    $sumlogL += log $P->{L}[$_][$_] for 0 .. $n - 1;
    my $nlZ = $sumlogL - $sumlZ - dot(\@tn, $mu) / 2 - $t2 / 2 + $t3 / 2 - $t4 / 2;
    # alpha for predictive means: tn - sW .* L^-T L^-1 (sW .* K tn)
    my @Ktn = map { dot($K->[$_], \@tn) } 0 .. $n - 1;
    my $sW  = $P->{sW};
    my $z   = chol_solve($P->{L}, [ map { $sW->[$_] * $Ktn[$_] } 0 .. $n - 1 ]);
    my @alpha = map { $tn[$_] - $sW->[$_] * $z->[$_] } 0 .. $n - 1;
    return {
        ttau => \@tt, tnu => \@tn, L => $P->{L}, sW => $sW, alpha => \@alpha,
        mu => $mu, var => $dg, logZ => -$nlZ, sweeps => $sweeps, converged => $conv,
        n => $n,
    };
}

# Predictive mean and variance at points given k* (cross-covariances with the
# training points) and k** (prior variance). Returns (mean, var, w) where w is
# reused for cross-covariances between predictions.
sub ep_predict ($st, $kstar, $kss) {
    my $sW = $st->{sW};
    my $w  = fwd_solve($st->{L}, [ map { $sW->[$_] * $kstar->[$_] } 0 .. $#$kstar ]);
    my $m  = dot($kstar, $st->{alpha});
    my $v  = $kss - dot($w, $w);
    $v = 1e-12 if $v < 1e-12;
    return ($m, $v, $w);
}

# Posterior covariance between two predictions: k(a,b) - w_a . w_b
sub ep_cross ($kab, $wa, $wb) { return $kab - dot($wa, $wb) }

1;
