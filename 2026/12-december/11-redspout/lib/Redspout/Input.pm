package Redspout::Input;
# Reads a village well survey (CSV) and the kit's colour-chart levels.
# Everything is validated and bounded before any model sees it.
use v5.36;
use Exporter 'import';
our @EXPORT_OK = qw(read_wells parse_wells parse_kit_levels kit_intervals
  read_text_file parse_number MAX_BYTES MAX_WELLS MAX_TESTED DEFAULT_KIT);

use constant MAX_BYTES  => 1_000_000;
use constant MAX_WELLS  => 600;
use constant MAX_TESTED => 400;
use constant MAX_LINE   => 2000;
use constant DEFAULT_KIT => '0,10,25,50,100,250,500';

my $NUM = qr/^[+-]?(?:\d{1,12}(?:\.\d{0,12})?|\.\d{1,12})(?:[eE][+-]?\d{1,3})?$/;

sub parse_number ($s, $what) {
    die "$what: '" . _show($s) . "' is not a number\n" unless defined $s && $s =~ $NUM;
    my $v = 0 + $s;
    die "$what: '" . _show($s) . "' is not finite\n" unless $v == $v && abs($v) < 1e300;
    return $v;
}

sub _show ($s) {
    $s //= '';
    $s = substr($s, 0, 40) . '...' if length $s > 40;
    $s =~ s/[^\x20-\x7E]/?/g;
    return $s;
}

# Read a regular file (never a link, device or FIFO), refusing anything larger
# than the cap so a hostile file cannot exhaust memory.
sub read_text_file ($path, $cap = MAX_BYTES) {
    die "no input file given\n" unless defined $path && length $path;
    die "input path is too long or contains a NUL byte\n"
      if length($path) > 4096 || $path =~ /\0/;
    my @st = lstat $path;
    die "cannot read '" . _show($path) . "': $!\n" unless @st;
    die "'" . _show($path) . "' is a symbolic link; give the real file\n" if -l _;
    die "'" . _show($path) . "' is not a regular file\n" unless -f _;
    die "'" . _show($path) . "' is larger than $cap bytes\n" if $st[7] > $cap;
    open(my $fh, '<:raw', $path) or die "cannot open '" . _show($path) . "': $!\n";
    my $buf = '';
    my $got = read($fh, $buf, $cap + 1);
    close $fh;
    die "cannot read '" . _show($path) . "'\n" unless defined $got;
    die "'" . _show($path) . "' is larger than $cap bytes\n" if length($buf) > $cap;
    return $buf;
}

sub read_wells ($path, %o) {
    return parse_wells(read_text_file($path), %o);
}

# "0,10,25,50,100,250,500" -> [0,10,25,50,100,250,500]
sub parse_kit_levels ($s) {
    $s //= DEFAULT_KIT;
    die "--kit-levels is too long\n" if length $s > 200;
    my @l = map { parse_number($_, 'kit level') } split /\s*,\s*/, $s, -1;
    die "a kit needs 2 to 20 colour-chart levels\n" unless @l >= 2 && @l <= 20;
    for my $i (0 .. $#l) {
        die "kit levels must be between 0 and 100000 ug/L\n" if $l[$i] < 0 || $l[$i] > 100000;
        die "kit levels must be strictly increasing\n" if $i && $l[$i] <= $l[ $i - 1 ];
    }
    return \@l;
}

# For each chart level, the interval of log concentration a reading at that
# level stands for: boundaries at geometric means of neighbouring levels
# (half the next level above a zero level). undef = open end.
sub kit_intervals ($levels) {
    my @b;
    for my $j (1 .. $#$levels) {
        my ($lo, $hi) = @$levels[ $j - 1, $j ];
        push @b, log($lo > 0 ? sqrt($lo * $hi) : $hi / 2);
    }
    my @iv;
    for my $j (0 .. $#$levels) {
        push @iv, [ $j == 0 ? undef : $b[ $j - 1 ], $j == $#$levels ? undef : $b[$j] ];
    }
    return \@iv;
}

sub parse_wells ($text, %o) {
    my $levels = $o{kit_levels} // parse_kit_levels(DEFAULT_KIT);
    die "the survey file is empty\n" unless defined $text && length $text;
    die "the survey file is larger than " . MAX_BYTES . " bytes\n" if length $text > MAX_BYTES;
    $text =~ s/^\xEF\xBB\xBF//;
    die "the survey file contains binary or control characters\n"
      if $text =~ /[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]/;
    my @lines = split /\r?\n|\r/, $text, -1;
    my ($hdr, @rows);
    my $ln = 0;
    for my $line (@lines) {
        $ln++;
        die "line $ln is longer than " . MAX_LINE . " characters\n" if length $line > MAX_LINE;
        $line =~ s/\s+$//;
        next if $line =~ /^\s*(?:#|$)/;
        if (!$hdr) { $hdr = [ $ln, $line ]; next }
        push @rows, [ $ln, $line ];
        die "more than " . MAX_WELLS . " wells; split the survey by village\n" if @rows > MAX_WELLS;
    }
    die "the survey file has no header line\n" unless $hdr;
    my @cols = map { lc s/^\s+|\s+$//gr } split /,/, $hdr->[1], -1;
    die "the header has too many columns\n" if @cols > 20;
    my %ix;
    for my $i (0 .. $#cols) {
        die "header column " . ($i + 1) . " is empty\n" unless length $cols[$i];
        die "header column '" . _show($cols[$i]) . "' appears twice\n" if exists $ix{ $cols[$i] };
        $ix{ $cols[$i] } = $i;
    }
    my $latlon = exists $ix{lat} && exists $ix{lon};
    my $xy     = exists $ix{x}   && exists $ix{y};
    die "the header needs either x,y (metres) or lat,lon columns\n" unless $latlon || $xy;
    die "the header has both x,y and lat,lon; keep one pair\n" if $latlon && $xy;
    for my $need (qw(id depth users test result)) {
        die "the header is missing the '$need' column\n" unless exists $ix{$need};
    }
    die "the survey has no wells\n" unless @rows;
    my (@w, %seen);
    my $tested = 0;
    my %lvl = map { ($levels->[$_] => $_) } 0 .. $#$levels;
    for my $r (@rows) {
        my ($n, $line) = @$r;
        my @f = map { s/^\s+|\s+$//gr } split /,/, $line, -1;
        die "line $n has " . scalar(@f) . " fields but the header has " . scalar(@cols) . "\n"
          unless @f == @cols;
        my %v = map { ($_ => $f[ $ix{$_} ]) } keys %ix;
        my $id = $v{id};
        die "line $n: well id '" . _show($id) . "' must be 1-32 letters, digits, '_', '.' or '-'\n"
          unless $id =~ /^[A-Za-z0-9_.\-]{1,32}$/;
        die "line $n: well id '$id' appears twice\n" if $seen{$id}++;
        my %w = (id => $id, line => $n);
        if ($xy) {
            $w{x} = parse_number($v{x}, "line $n x");
            $w{y} = parse_number($v{y}, "line $n y");
            die "line $n: x and y must be within 1000 km of the origin (metres)\n"
              if abs($w{x}) > 1e6 || abs($w{y}) > 1e6;
        }
        else {
            $w{lat} = parse_number($v{lat}, "line $n lat");
            $w{lon} = parse_number($v{lon}, "line $n lon");
            die "line $n: latitude must be within +-85 degrees\n"  if abs($w{lat}) > 85;
            die "line $n: longitude must be within +-180 degrees\n" if abs($w{lon}) > 180;
        }
        $w{depth} = parse_number($v{depth}, "line $n depth");
        die "line $n: depth must be 1 to 1000 metres\n" if $w{depth} < 1 || $w{depth} > 1000;
        die "line $n: users must be a whole number of households, 0 to 10000\n"
          unless $v{users} =~ /^\d{1,5}$/ && $v{users} <= 10000;
        $w{users} = 0 + $v{users};
        my $t = lc $v{test};
        my $res = $v{result};
        if ($t eq 'none' || $t eq '') {
            die "line $n: an untested well must have an empty result or '-'\n"
              unless $res eq '' || $res eq '-';
            $w{test} = 'none';
        }
        elsif ($t eq 'kit') {
            my $val = parse_number($res, "line $n kit reading");
            my ($j) = grep { abs($levels->[$_] - $val) < 1e-9 } 0 .. $#$levels;
            die "line $n: kit reading $val is not one of the chart levels ("
              . join(',', @$levels) . ")\n"
              unless defined $j;
            @w{qw(test result level)} = ('kit', $val, $j);
            $tested++;
        }
        elsif ($t eq 'lab') {
            if ($res =~ /^<\s*(.+)$/) {
                my $dl = parse_number($1, "line $n lab detection limit");
                die "line $n: detection limit must be above 0 and at most 1000 ug/L\n"
                  unless $dl > 0 && $dl <= 1000;
                @w{qw(test result censored)} = ('lab', $dl, 1);
            }
            else {
                my $val = parse_number($res, "line $n lab result");
                die "line $n: a lab result must be above 0 and at most 100000 ug/L"
                  . " (write '<1' for below a 1 ug/L detection limit)\n"
                  unless $val > 0 && $val <= 100000;
                @w{qw(test result censored)} = ('lab', $val, 0);
            }
            $tested++;
        }
        elsif ($t eq 'spout') {
            my $c = lc $res;
            die "line $n: a painted spout is 'red' or 'green'\n" unless $c eq 'red' || $c eq 'green';
            @w{qw(test result)} = ('spout', $c);
            $tested++;
        }
        else {
            die "line $n: test must be kit, lab, spout or none\n";
        }
        push @w, \%w;
    }
    die "more than " . MAX_TESTED . " tested wells; split the survey by village\n"
      if $tested > MAX_TESTED;
    die "at least 3 wells must have a kit or lab result\n" if $tested < 3;
    _project(\@w) if $latlon;
    my ($x0, $x1, $y0, $y1) = (9**9**9, -9**9**9, 9**9**9, -9**9**9);
    for (@w) {
        $x0 = $_->{x} if $_->{x} < $x0;
        $x1 = $_->{x} if $_->{x} > $x1;
        $y0 = $_->{y} if $_->{y} < $y0;
        $y1 = $_->{y} if $_->{y} > $y1;
    }
    die "the wells span more than 50 km; split the survey by village\n"
      if $x1 - $x0 > 50_000 || $y1 - $y0 > 50_000;
    return \@w;
}

# Local equirectangular projection about the survey's centre: error under
# 0.1% over the 50 km a survey may span.
sub _project ($w) {
    my ($la, $lo) = (0, 0);
    $la += $_->{lat} / @$w for @$w;
    my $ref = $w->[0]{lon};    # unwrap longitudes around the first well
    for (@$w) {
        my $d = $_->{lon} - $ref;
        $d -= 360 while $d > 180;
        $d += 360 while $d < -180;
        $_->{dlon} = $d;
        $lo += $d / @$w;
    }
    my $R  = 6371008.8;
    my $k  = 3.14159265358979323846 / 180;
    my $cl = cos($la * $k);
    for (@$w) {
        $_->{x} = $R * ($_->{dlon} - $lo) * $k * $cl;
        $_->{y} = $R * ($_->{lat} - $la) * $k;
        delete $_->{dlon};
    }
    return;
}

1;
