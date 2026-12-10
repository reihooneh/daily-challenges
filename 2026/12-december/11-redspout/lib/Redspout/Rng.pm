package Redspout::Rng;
# Marsaglia's xorshift128 (J. Stat. Software 8(14), 2003) on 32-bit words,
# seeded through an LCG, with Box-Muller normals. Deterministic on every
# platform, so validation numbers reproduce exactly.
use v5.36;

sub new ($class, $seed = 1) {
    die "seed must be a whole number below 2^32\n"
      unless defined $seed && $seed =~ /^\d{1,10}$/ && $seed < 4294967296;
    my $s = $seed;
    my @st;
    for (1 .. 4) {
        $s = ($s * 1664525 + 1013904223) & 0xFFFFFFFF;
        push @st, $s || 0x9E3779B9;
    }
    my $self = bless { s => \@st, spare => undef }, $class;
    $self->u32 for 1 .. 8;
    return $self;
}

sub u32 ($self) {
    my $s = $self->{s};
    my $t = $s->[0];
    $t ^= ($t << 11) & 0xFFFFFFFF;
    $t ^= $t >> 8;
    my $w = $s->[3];
    @$s[ 0, 1, 2 ] = @$s[ 1, 2, 3 ];
    $s->[3] = ($w ^ ($w >> 19) ^ $t) & 0xFFFFFFFF;
    return $s->[3];
}

sub uniform ($self) { return ($self->u32 + 0.5) / 4294967296 }

sub below ($self, $n) { return int($self->uniform * $n) }

sub normal ($self) {
    if (defined(my $z = $self->{spare})) { $self->{spare} = undef; return $z }
    my $u1 = $self->uniform;
    my $u2 = $self->uniform;
    my $r  = sqrt(-2 * log $u1);
    my $th = 2 * 3.14159265358979323846 * $u2;
    $self->{spare} = $r * sin $th;
    return $r * cos $th;
}

sub shuffle ($self, @items) {
    for (my $i = $#items; $i > 0; $i--) {
        my $j = $self->below($i + 1);
        @items[ $i, $j ] = @items[ $j, $i ];
    }
    return @items;
}

1;
