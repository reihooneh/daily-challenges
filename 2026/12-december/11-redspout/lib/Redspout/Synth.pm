package Redspout::Synth;
# Synthetic villages with a known arsenic field, for validation, tests and
# the example survey. The truth is drawn from the same model family the
# fitter assumes but with a FIXED depth trend (no prior on beta) of a
# slightly different shape: shallow wells (10-60 m) typically 25-80 ug/L,
# deep wells (>150 m) a few ug/L.
use v5.36;
use Exporter 'import';
our @EXPORT_OK = qw(make_village kit_reading to_csv trend TRUE_HYPER);
use Redspout::Rng;
use Redspout::Linalg qw(chol_safe);
use Redspout::Input qw(kit_intervals);

use constant TRUE_HYPER => { sigma => 1.0, lh => 250, lz => 35, tau => 0.35, sk => 0.3 };
# True depth trend: ln(15 ug/L) at 5 m rising to ln(80) at 30 m, then falling
# to ln(2) by 200 m. Its knot (30 m) deliberately differs from the model's
# (40 m), so validation includes some misspecification.
sub trend ($depth) {
    return log(15) + (log(80) - log(15)) * (($depth < 30 ? $depth : 30) - 5) / 25
      if $depth <= 30;
    return log(80) + (log(2) - log(80)) * ($depth - 30) / 170;
}

sub kit_reading ($rng, $lnas, $levels, $sk) {
    my $iv = kit_intervals($levels);
    my $r  = $lnas + $sk * $rng->normal;
    for my $j (0 .. $#$iv) {
        my ($a, $b) = @{ $iv->[$j] };
        return $j if (!defined $a || $r > $a) && (!defined $b || $r <= $b);
    }
    return $#$iv;
}

# Options: n (wells), tested (fraction kit-tested), lab (fraction lab),
# width, height (m), deep (fraction deep wells), seed, hyper, levels.
sub make_village (%o) {
    my $rng    = Redspout::Rng->new($o{seed} // 1);
    my $n      = $o{n} // 140;
    my $hp     = $o{hyper} // TRUE_HYPER;
    my $levels = $o{levels} // [ 0, 10, 25, 50, 100, 250, 500 ];
    my ($W, $H) = ($o{width} // 1200, $o{height} // 800);
    my $fdeep  = $o{deep} // 0.15;
    my @w;
    # households cluster into a few hamlets
    my @hub = map { [ $W * (0.15 + 0.7 * $rng->uniform), $H * (0.15 + 0.7 * $rng->uniform) ] } 1 .. 4;
    for my $i (1 .. $n) {
        my ($x, $y);
        if ($rng->uniform < 0.7) {
            my $c = $hub[ $rng->below(scalar @hub) ];
            ($x, $y) = ($c->[0] + 110 * $rng->normal, $c->[1] + 110 * $rng->normal);
        }
        else { ($x, $y) = ($W * $rng->uniform, $H * $rng->uniform) }
        $x = $x < 0 ? 0 : $x > $W ? $W : $x;
        $y = $y < 0 ? 0 : $y > $H ? $H : $y;
        my $deep  = $rng->uniform < $fdeep;
        my $depth = $deep ? 150 + 110 * $rng->uniform : 10 + 50 * $rng->uniform;
        my $users = $deep ? 10 + $rng->below(25) : 1 + $rng->below(6);
        push @w, { id => sprintf('W%03d', $i), x => sprintf('%.1f', $x) + 0,
            y => sprintf('%.1f', $y) + 0, depth => int($depth + 0.5), users => $users };
    }
    # draw the latent field jointly
    my @K;
    for my $i (0 .. $n - 1) {
        for my $j (0 .. $i) {
            my ($p, $q) = ($w[$i], $w[$j]);
            my $r = sqrt((($p->{x} - $q->{x})**2 + ($p->{y} - $q->{y})**2) / $hp->{lh}**2
                  + ($p->{depth} - $q->{depth})**2 / $hp->{lz}**2);
            my $k = $hp->{sigma}**2 * exp(-$r) + ($i == $j ? $hp->{tau}**2 + 1e-9 : 0);
            $K[$i][$j] = $K[$j][$i] = $k;
        }
    }
    my ($L) = chol_safe(\@K);
    my @z = map { $rng->normal } 1 .. $n;
    for my $i (0 .. $n - 1) {
        my $g = 0;
        $g += $L->[$i][$_] * $z[$_] for 0 .. $i;
        $w[$i]{true_ln} = trend($w[$i]{depth}) + $g;
    }
    my $pt = $o{tested} // 0.55;
    my $pl = $o{lab}    // 0.05;
    for my $w (@w) {
        my $u = $rng->uniform;
        if ($u < $pl) {
            my $v = exp($w->{true_ln} + 0.1 * $rng->normal);
            if ($v < 1) { @$w{qw(test result censored)} = ('lab', 1, 1) }
            else { @$w{qw(test result censored)} = ('lab', sprintf('%.3g', $v) + 0, 0) }
        }
        elsif ($u < $pl + $pt && $o{spout}) {
            my $r = $w->{true_ln} + $hp->{sk} * $rng->normal;
            @$w{qw(test result)} = ('spout', $r > log(50) ? 'red' : 'green');
        }
        elsif ($u < $pl + $pt) {
            my $j = kit_reading($rng, $w->{true_ln}, $levels, $hp->{sk});
            @$w{qw(test result level)} = ('kit', $levels->[$j], $j);
        }
        else { $w->{test} = 'none' }
    }
    return \@w;
}

sub to_csv ($wells, $note = '') {
    my $s = $note;
    $s .= "id,x,y,depth,users,test,result\n";
    for my $w (@$wells) {
        my $r = $w->{test} eq 'none' ? '' : $w->{test} eq 'lab' && $w->{censored} ? "<$w->{result}" : $w->{result};
        $s .= join(',', $w->{id}, $w->{x}, $w->{y}, $w->{depth}, $w->{users}, $w->{test}, $r) . "\n";
    }
    return $s;
}

1;
