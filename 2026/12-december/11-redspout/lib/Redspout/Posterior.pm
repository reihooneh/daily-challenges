package Redspout::Posterior;
# A fitted field: predictions anywhere, joint covariances between wells.
# Built by Redspout::Model::posterior.
use v5.36;
use Redspout::EP qw(ep_predict ep_cross);
use Redspout::Normal qw(Phi);

sub logZ ($self) { return $self->{ep}{logZ} }
sub hyper ($self) { return $self->{hp} }

# k* and k** for a point; a well that is itself a training point gets its
# own nugget in the cross-covariance (it is the same physical well).
sub _kvec ($self, $p) {
    my $hp = $self->{hp};
    my $ti = $self->{tix}{$p};
    my @k;
    if (defined $ti) { @k = @{ $self->{K}[$ti] } }
    else { @k = map { Redspout::Model::kcov($hp, $p, $_, 0) } @{ $self->{train} } }
    return (\@k, Redspout::Model::kcov($hp, $p, $p, 1));
}

# Predictive N(m, v) of ln As for a well (existing or hypothetical, with
# x, y, depth). For a new well v includes the nugget.
sub predict ($self, $p) {
    my ($k, $kss) = $self->_kvec($p);
    my ($m, $v) = ep_predict($self->{ep}, $k, $kss);
    return ($m, $v);
}

# Joint predictive over a list of wells: (means, covariance matrix).
sub joint ($self, $pts) {
    my (@m, @W);
    for my $p (@$pts) {
        my ($k, $kss) = $self->_kvec($p);
        my ($mm, undef, $w) = ep_predict($self->{ep}, $k, $kss);
        push @m, $mm;
        push @W, $w;
    }
    my $hp = $self->{hp};
    my @C;
    for my $i (0 .. $#$pts) {
        for my $j (0 .. $i) {
            my $kab = Redspout::Model::kcov($hp, $pts->[$i], $pts->[$j], $i == $j);
            my $c   = ep_cross($kab, $W[$i], $W[$j]);
            $c = 1e-12 if $i == $j && $c < 1e-12;
            $C[$i][$j] = $C[$j][$i] = $c;
        }
    }
    return (\@m, \@C);
}

# P(As > T) under N(m, v) of ln As.
sub p_exceed ($m, $v, $T) { return 1 - Phi((log($T) - $m) / sqrt $v) }

# Lognormal mean concentration.
sub mean_conc ($m, $v) { return exp($m + $v / 2) }

1;
