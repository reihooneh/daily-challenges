package Redspout::Model;
# The arsenic field model.
#
#   ln As(well) = h(depth)^T beta + g(x, y, depth) + e_well
#   g ~ GP(0, sigma^2 exp(-r)),  r = sqrt(dh^2/Lh^2 + dz^2/Lz^2)
#   e_well ~ N(0, tau^2)          (well-to-well "nugget" variation)
#   beta ~ N(0, B)                (piecewise-linear depth trend, integrated out)
#
# The exponential kernel with geometric anisotropy lets arsenic stay alike
# over hundreds of metres sideways but change within tens of metres of depth,
# which is how Bengal-basin aquifers behave. Integrating beta out exactly
# adds h^T B h' to the kernel (Rasmussen & Williams 2006, section 2.7).
#
# Observations: a field kit reading at chart level j means the kit's own
# reading, ln As + N(0, sk^2), fell in that level's interval (an ordinal
# probit likelihood, as in Chu & Ghahramani 2005); a spout painted red or
# green in a past screening campaign says the same about one cut-off (50
# ug/L in Bangladesh); a lab result is
# ln As + N(0, 0.1^2), or censored below its detection limit.
use v5.36;
use Exporter 'import';
our @EXPORT_OK = qw(default_hyper hyper_from_string hyper_to_string basis kcov
  make_sites posterior LAB_SD HYPER_NAMES);
use Redspout::EP qw(ep_run);
use Redspout::Posterior;
use Redspout::Input qw(kit_intervals parse_number);

use constant LAB_SD      => 0.10;
use constant HYPER_NAMES => qw(sigma lh lz tau sk);
my @BPRIOR = (9, 9, 9);    # prior variances of the depth-trend coefficients

my %RANGE = (
    sigma => [ 0.02, 10 ], lh => [ 5, 20000 ], lz => [ 1, 1000 ],
    tau   => [ 0.01, 5 ],  sk => [ 0.02, 3 ],
);

sub default_hyper () { return { sigma => 1.0, lh => 300, lz => 40, tau => 0.4, sk => 0.3 } }

sub hyper_from_string ($s) {
    die "--hyper is too long\n" if length $s > 300;
    my %h = %{ default_hyper() };
    for my $kv (split /\s*,\s*/, $s) {
        my ($k, $v) = $kv =~ /^(\w+)=(.+)$/ or die "--hyper wants name=value pairs, e.g. sigma=1,lh=300\n";
        die "--hyper: unknown parameter '$k' (sigma, lh, lz, tau, sk)\n" unless $RANGE{$k};
        $v = parse_number($v, "--hyper $k");
        die "--hyper $k must be between $RANGE{$k}[0] and $RANGE{$k}[1]\n"
          if $v < $RANGE{$k}[0] || $v > $RANGE{$k}[1];
        $h{$k} = $v;
    }
    return \%h;
}

sub hyper_to_string ($h) {
    return join ',', map { sprintf '%s=%.4g', $_, $h->{$_} } HYPER_NAMES;
}

sub hyper_range ($k) { return @{ $RANGE{$k} } }

# Depth trend: a linear spline with a knot at 40 m, i.e. one slope for the
# young shallow aquifer and another below it. A quadratic would invent a
# hump in the depth gap most surveys have between ~60 m and ~150 m.
use constant KNOT => 40;

sub basis ($depth) {
    return [ 1, ($depth < KNOT ? $depth : KNOT) / 100, ($depth > KNOT ? $depth - KNOT : 0) / 100 ];
}

# Prior covariance between two points (hashes with x, y, depth and a cached
# basis {h}); $same adds the nugget (the same physical well).
sub kcov ($hp, $p, $q, $same) {
    my $dx = $p->{x} - $q->{x};
    my $dy = $p->{y} - $q->{y};
    my $dz = $p->{depth} - $q->{depth};
    my $r  = sqrt(($dx * $dx + $dy * $dy) / ($hp->{lh}**2) + $dz * $dz / ($hp->{lz}**2));
    my $k  = $hp->{sigma}**2 * exp(-$r);
    my ($hp_, $hq) = ($p->{h} //= basis($p->{depth}), $q->{h} //= basis($q->{depth}));
    $k += $BPRIOR[$_] * $hp_->[$_] * $hq->[$_] for 0 .. 2;
    $k += $hp->{tau}**2 if $same;
    return $k;
}

sub make_sites ($wells, $hp, $levels, $spout = 50) {
    my $iv = kit_intervals($levels);
    my @s;
    for my $w (@$wells) {
        if ($w->{test} eq 'kit') {
            my ($a, $b) = @{ $iv->[ $w->{level} ] };
            push @s, { type => 'interval', a => $a, b => $b, s => $hp->{sk} };
        }
        elsif ($w->{test} eq 'spout') {
            my $b = log($spout);
            push @s, { type => 'interval', a => ($w->{result} eq 'red' ? $b : undef),
                b => ($w->{result} eq 'red' ? undef : $b), s => $hp->{sk} };
        }
        elsif ($w->{censored}) {
            push @s, { type => 'interval', a => undef, b => log($w->{result}), s => LAB_SD };
        }
        else {
            push @s, { type => 'gauss', y => log($w->{result}), s => LAB_SD };
        }
    }
    return \@s;
}

# Fit EP for the tested wells under hyperparameters $hp and return a
# posterior object that predicts anywhere.
sub posterior ($wells, $hp, $levels, %o) {
    my @train = grep { $_->{test} ne 'none' } @$wells;
    die "no tested wells\n" unless @train;
    my $n = @train;
    my @K;
    for my $i (0 .. $n - 1) {
        for my $j (0 .. $i) {
            my $k = kcov($hp, $train[$i], $train[$j], $i == $j);
            $K[$i][$j] = $K[$j][$i] = $k;
        }
    }
    my $sites = make_sites(\@train, $hp, $levels);
    my $st    = ep_run(\@K, $sites, %o);
    my %tix;
    $tix{ $train[$_] } = $_ for 0 .. $n - 1;
    return bless { hp => $hp, train => \@train, K => \@K, ep => $st, tix => \%tix,
        wells => $wells, levels => $levels, sites => $sites }, 'Redspout::Posterior';
}

1;
