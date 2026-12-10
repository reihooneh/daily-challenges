package Redspout::Risk;
# What the village's water is doing to the people who drink it, with honest
# error bars.
#
# Draws joint samples of every well's concentration from the posterior
# (Cholesky of the joint predictive covariance, so neighbouring wells move
# together, as they do in reality) and, for each draw, counts people above
# the WHO guideline (10 ug/L) and the Bangladesh standard (50 ug/L), the
# mean concentration people drink, and expected excess lifetime cancer cases
# under a linear slope factor:
#
#   risk = SF * C * IR / BW        (US EPA 1989, RAGS Part A, ch. 6/8)
#
# with C in mg/L, IR litres/day, BW kg, SF per (mg/kg/day). The slope factor
# is a policy input, not a fact (see README); it is a command-line option.
# Optionally applies a switching plan first, to show what it would change.
use v5.36;
use Exporter 'import';
our @EXPORT_OK = qw(village_risk quantile);
use Redspout::Linalg qw(chol_safe);
use Redspout::Rng;

sub quantile ($sorted, $q) {
    my $n = @$sorted;
    return undef unless $n;  ## no critic (ProhibitExplicitReturnUndef) -- callers use it in list context
    my $h = ($n - 1) * $q;
    my $l = int $h;
    return $sorted->[$l] if $l >= $n - 1;
    return $sorted->[$l] + ($h - $l) * ($sorted->[ $l + 1 ] - $sorted->[$l]);
}

# Options: draws (default 400), seed, hh (people per household, 4.2),
# ir (L/day, 3), bw (kg, 60), sf (per mg/kg/day, 1.5), uses (from a switch plan).
sub village_risk ($post, %o) {
    my $S   = $o{draws} // 400;
    my $rng = Redspout::Rng->new($o{seed} // 1);
    my $hh  = $o{hh} // 4.2;
    my $ir  = $o{ir} // 3;
    my $bw  = $o{bw} // 60;
    my $sf  = $o{sf} // 1.5;
    my @A   = grep { $_->{users} } @{ $post->{wells} };
    die "no well has users\n" unless @A;
    my ($m, $C) = $post->joint(\@A);
    my ($L) = chol_safe($C);
    my %ix;
    $ix{ $A[$_]{id} } = $_ for 0 .. $#A;
    # who drinks from which well: [group index, drink-from index, households]
    my @flows;
    for my $i (0 .. $#A) {
        my $u = $o{uses} && $o{uses}{ $A[$i]{id} };
        if ($u) {
            for my $to (sort keys %$u) {
                my $j = $ix{$to};
                $j = $i unless defined $j;    # receiver without users of its own
                push @flows, [ $i, $j, $u->{$to}, $to ];
            }
        }
        else { push @flows, [ $i, $i, $A[$i]{users} ] }
    }
    # receivers that have no users are not in A: predict them separately
    my %extra;
    for my $f (@flows) {
        next unless defined $f->[3] && !defined $ix{ $f->[3] };
        $extra{ $f->[3] } = 1;
    }
    my %wid = map { ($_->{id} => $_) } @{ $post->{wells} };
    my @X = sort keys %extra;
    if (@X) {
        my @all = (@A, map { $wid{$_} } @X);
        ($m, $C) = $post->joint(\@all);
        ($L) = chol_safe($C);
        $ix{ $X[$_] } = @A + $_ for 0 .. $#X;
        for my $f (@flows) { $f->[1] = $ix{ $f->[3] } if defined $f->[3] }
    }
    my $n = @$m;
    my (@over50, @over10, @meanc, @cases);
    my $people = 0;
    $people += $_->[2] * $hh for @flows;
    for (1 .. $S) {
        my @z = map { $rng->normal } 1 .. $n;
        my @c;
        for my $i (0 .. $n - 1) {
            my $g  = 0;
            my $Li = $L->[$i];
            $g += $Li->[$_] * $z[$_] for 0 .. $i;
            $c[$i] = exp($m->[$i] + $g);
        }
        my ($o50, $o10, $sc, $cs) = (0, 0, 0, 0);
        for my $f (@flows) {
            my $p  = $f->[2] * $hh;
            my $cc = $c[ $f->[1] ];
            $o50 += $p if $cc > 50;
            $o10 += $p if $cc > 10;
            $sc  += $p * $cc;
            $cs  += $p * $sf * ($cc / 1000) * $ir / $bw;
        }
        push @over50, $o50;
        push @over10, $o10;
        push @meanc,  $people ? $sc / $people : 0;
        push @cases,  $cs;
    }
    my %out = (people => $people, draws => $S);
    for ([ over50 => \@over50 ], [ over10 => \@over10 ], [ mean_conc => \@meanc ], [ cases => \@cases ]) {
        my ($k, $v) = @$_;
        my @s = sort { $a <=> $b } @$v;
        my $mean = 0;
        $mean += $_ / @s for @s;
        $out{$k} = { mean => $mean, lo => quantile(\@s, 0.05), hi => quantile(\@s, 0.95) };
    }
    return \%out;
}

1;
