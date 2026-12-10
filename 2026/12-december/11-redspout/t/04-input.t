use v5.36;
use FindBin qw($RealBin);
use lib "$RealBin/../lib";
use Test::More;
use File::Temp qw(tempdir);
use Redspout::Input qw(parse_wells read_wells parse_kit_levels kit_intervals MAX_BYTES);
use Redspout::Rng;

my $ok = "id,x,y,depth,users,test,result\nA,0,0,30,4,kit,50\nB,100,0,25,2,lab,37.5\nC,0,90,200,20,lab,<1\nD,50,50,20,3,none,\nE,10,10,15,1,spout,RED\n";
my $w = parse_wells($ok);
is(scalar @$w, 5, 'five wells');
is($w->[0]{level}, 3, 'kit level index');
ok($w->[2]{censored}, 'below detection limit is censored');
is($w->[4]{result}, 'red', 'spout colour normalised');
is($w->[3]{test}, 'none', 'untested');

# BOM, CRLF, comments, column order and extra columns
my $messy = "\xEF\xBB\xBF# survey\r\nresult,Test,users,depth,id,y,x,village\r\n100,kit,3,40,P1,5,5,north\r\n<5,lab,2,22,P2,9,1,north\r\n,none,1,30,P3,0,0,south\r\n0,kit,1,30,P4,3,3,south\r\n";
my $m = parse_wells($messy);
is($m->[0]{result}, 100, 'columns found by name');

# lat/lon projected to metres
my $ll = parse_wells("id,lat,lon,depth,users,test,result\na,23.5,90.0,30,1,kit,10\nb,23.5,90.01,30,1,kit,10\nc,23.51,90.0,30,1,kit,10\n");
my $dx = $ll->[1]{x} - $ll->[0]{x};
cmp_ok(abs($dx - 1019.6), '<', 2, '0.01 degree of longitude at 23.5N is ~1020 m');
cmp_ok(abs(($ll->[2]{y} - $ll->[0]{y}) - 1111.95), '<', 1, '0.01 degree of latitude is ~1112 m');

my $hdr = "id,x,y,depth,users,test,result\n";
my $tail = "Y1,0,0,30,1,kit,10\nY2,1,1,30,1,kit,10\nY3,2,2,30,1,kit,10\n";
my %bad = (
    ''                                         => qr/empty/,
    "# only a comment\n"                        => qr/no header/,
    "id,x,y,depth,users,test\n"                => qr/missing the 'result'/,
    "id,depth,users,test,result\n"             => qr/x,y .* or lat,lon/,
    $hdr                                       => qr/no wells/,
    $hdr . "A,0,0,30,1,kit,10\n"               => qr/at least 3/,
    $hdr . "A,0,0,30,1,kit,11\n$tail"          => qr/not one of the chart levels/,
    $hdr . "A,0,0,0,1,kit,10\n$tail"           => qr/depth must be 1 to 1000/,
    $hdr . "A,0,0,30,1.5,kit,10\n$tail"        => qr/whole number of households/,
    $hdr . "A,0,0,30,1,kit,10\nA,1,1,30,1,kit,10\n$tail" => qr/appears twice/,
    $hdr . "A;rm -rf,0,0,30,1,kit,10\n$tail"   => qr/well id/,
    $hdr . "A,0,0,30,1,boil,10\n$tail"         => qr/kit, lab, spout or none/,
    $hdr . "A,nan,0,30,1,kit,10\n$tail"        => qr/not a number/,
    $hdr . "A,1e999,0,30,1,kit,10\n$tail"      => qr/not a number|not finite/,
    $hdr . "A,0,0,30,1,lab,-4\n$tail"          => qr/above 0/,
    $hdr . "A,0,0,30,1,lab,<0\n$tail"          => qr/detection limit/,
    $hdr . "A,0,0,30,1,none,5\n$tail"          => qr/untested well/,
    $hdr . "A,0,0,30,1,spout,blue\n$tail"      => qr/red' or 'green/,
    $hdr . "A,0,0,30,1,kit\n$tail"             => qr/fields but the header/,
    $hdr . "A,0,0,30,1,kit,10\x00\n$tail"      => qr/binary/,
    $hdr . "A,0,0,30,1,kit,10\nB,90000,0,30,1,kit,10\n$tail" => qr/span more than 50 km/,
    "id,x,y,depth,users,test,result,x\n"       => qr/appears twice/,
    $hdr . ('A' x 3000) . "\n"                 => qr/longer than/,
);
for my $in (sort keys %bad) {
    eval { parse_wells($in) };
    like($@, $bad{$in}, 'rejects: ' . substr($in =~ s/\n/\\n/gr =~ s/[^\x20-\x7e]/?/gr, 0, 50));
}
# too many wells
my $many = $hdr . join('', map { "w$_,$_,0,30,1,kit,10\n" } 1 .. 601);
eval { parse_wells($many) };
like($@, qr/more than 600 wells/, 'well cap');

# kit levels
is_deeply(parse_kit_levels('0, 50'), [ 0, 50 ], 'two-level kit');
for my $b ('', '10', '50,10', '0,0,10', '-1,10', 'a,b', join(',', 1 .. 21)) {
    eval { parse_kit_levels($b) };
    ok($@, "kit levels '$b' rejected");
}
my $iv = kit_intervals([ 0, 10, 50 ]);
ok(!defined $iv->[0][0] && abs($iv->[0][1] - log 5) < 1e-12, 'zero level ends at half the next');
ok(abs($iv->[1][1] - log(sqrt 500)) < 1e-12, 'geometric-mean boundary');
ok(!defined $iv->[2][1], 'top level open-ended');

# files: regular files only, size cap, no symlinks or directories
my $dir = tempdir(CLEANUP => 1);
my $f = "$dir/s.csv";
open my $fh, '>', $f or die; print $fh $ok; close $fh;
is(scalar @{ read_wells($f) }, 5, 'reads a file');
symlink($f, "$dir/link.csv");
eval { read_wells("$dir/link.csv") };
like($@, qr/symbolic link/, 'refuses symlinks');
eval { read_wells($dir) };
like($@, qr/not a regular file/, 'refuses directories');
eval { read_wells("$dir/missing.csv") };
like($@, qr/cannot read/, 'missing file');
eval { read_wells("a\0b") };
like($@, qr/NUL/, 'NUL in path');
open $fh, '>', "$dir/big.csv" or die; print $fh 'x' x (MAX_BYTES + 1); close $fh;
eval { read_wells("$dir/big.csv") };
like($@, qr/larger than/, 'size cap');

# fuzz: random mutations of a valid file either parse or die with a clean
# one-line message, never a Perl warning or crash
my $rng = Redspout::Rng->new(9);
my @warn;
local $SIG{__WARN__} = sub { push @warn, @_ };
my @alpha = split //, "0123456789,.-<>#\n\r abcRED\x00\xff\"';";
my ($okc, $errc) = (0, 0);
for my $i (1 .. 600) {
    my @c = split //, $ok;
    for (1 .. 1 + $rng->below(6)) {
        my $op = $rng->below(3);
        my $p = $rng->below(scalar @c);
        if    ($op == 0) { splice @c, $p, 1 }
        elsif ($op == 1) { splice @c, $p, 0, $alpha[ $rng->below(scalar @alpha) ] }
        else             { $c[$p] = $alpha[ $rng->below(scalar @alpha) ] }
    }
    my $r = eval { parse_wells(join '', @c) };
    if ($r) { $okc++ } else { $errc++; like($@, qr/^[^\n]+\n\z/, 'one-line error') if $i % 50 == 0 }
}
is(scalar @warn, 0, 'no warnings under fuzzing');
ok($okc > 0 && $errc > 0, "fuzz exercised both paths ($okc ok, $errc rejected)");
done_testing;
