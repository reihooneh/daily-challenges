use v5.36;
use FindBin qw($RealBin);
use lib "$RealBin/../lib";
use Test::More;
use File::Temp qw(tempdir);

my $bin = "$RealBin/../bin/redspout";
my $ex  = "$RealBin/../examples/village.csv";
my $H   = '--hyper=sigma=1.018,lh=386.9,lz=37.47,tau=0.3473,sk=0.3533';
my $dir = tempdir(CLEANUP => 1);

# run without a shell: arguments go straight to execvp
sub run (@a) {
    my $pid = open(my $fh, '-|') // die "fork: $!";
    if (!$pid) { open STDERR, '>&', \*STDOUT; exec $^X, $bin, @a; exit 127 }
    local $/;
    my $out = <$fh> // '';
    close $fh;
    return ($? >> 8, $out);
}

my ($rc, $out) = run();
is($rc, 0, 'no arguments prints usage');
like($out, qr/usage: redspout/, 'usage text');
($rc, $out) = run('check', $ex);
is($rc, 0, 'check runs');
like($out, qr/140 wells/, 'check counts wells');
($rc, $out) = run('map', $ex, $H);
is($rc, 0, 'map runs');
like($out, qr/P\(As > 50 ug\/L\)/, 'map header');
($rc, $out) = run('plan', $ex, $H, '--k=3');
like($out, qr/^\s+3\s+W\d+/m, 'three tests planned');
($rc, $out) = run('switch', $ex, $H);
like($out, qr/mean expected arsenic drunk/, 'switch summary');
($rc, $out) = run('drill', $ex, $H, '--at=300,700');
like($out, qr/shallowest at target|no depth reaches/, 'depth profile at a point');
($rc, $out) = run('risk', $ex, $H, '--draws=50', '--with-switch');
like($out, qr/After the switching plan/, 'risk before and after');
($rc, $out) = run('demo', '--seed=2', '--wells=30', '--spout');
like($out, qr/,spout,(red|green)/, 'demo can write spout records');

my $html = "$dir/r.html";
($rc, $out) = run('report', $ex, $H, "--out=$html");
is($rc, 0, 'report runs');
open my $fh, '<', $html or die;
my $page = do { local $/; <$fh> };
close $fh;
like($page, qr/Content-Security-Policy" content="default-src 'none'; style-src 'sha256-[A-Za-z0-9+\/]{43}='/, 'strict CSP with a style hash');
unlike($page, qr/<script|https?:\/\/|style="/i, 'no scripts, remote URLs or inline style attributes');
require Digest::SHA;
my ($css) = $page =~ /<style>(.*?)<\/style>/s;
my ($hash) = $page =~ /'sha256-([^']+)'/;
is($hash, Digest::SHA::sha256_base64($css) . '=', 'the CSP hash matches the stylesheet');

# hostile and wrong input fails cleanly with exit code 2
for my $c ([ 'Bogus', qr/unknown command/ ], [ 'check', qr/needs one survey file/ ],
    [ 'check', '/etc', qr/not a regular file/ ], [ 'map', $ex, '--hyper=lh=-5', qr/between/ ],
    [ 'map', $ex, '--hyper=evil=1', qr/unknown parameter/ ], [ 'plan', $ex, $H, '--k=1e9', qr/between/ ],
    [ 'report', $ex, $H, '--out=/tmp/x.sh', qr/\.html/ ], [ 'map', $ex, $H, '--threshold=abc', qr/not a number/ ],
    [ 'drill', $ex, $H, '--at=1;2', qr/X,Y/ ], [ 'validate', $ex, qr/takes no file/ ],
    [ 'check', $ex, '--time-limit=0', qr/between/ ]) {
    my $re = pop @$c;
    my ($r, $o) = run(@$c);
    is($r, 2, "exit 2: @$c[0..0]");
    like($o, $re, "message for @{[ join ' ', map { substr($_, 0, 20) } @$c ]}");
    unlike($o, qr/ at \S+ line \d+/, 'no Perl internals in the message');
}
done_testing;
