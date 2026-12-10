package Redspout::Report;
# Everything a person reads: terminal tables, a text map of the village and
# a self-contained HTML report in a Wabi-Sabi style (washi-paper ground, ink
# and clay, uneven hand-drawn edges, generous asymmetric space). The page has
# no scripts, no remote fonts or images and a strict Content-Security-Policy
# whose only allowance is the hash of its one stylesheet.
use v5.36;
use Exporter 'import';
our @EXPORT_OK = qw(text_map check_text fit_text wells_text plan_text switch_text
  drill_text risk_text validate_text html_report esc);
use Digest::SHA qw(sha256_base64);
use Redspout::Normal qw(Phi);
use Redspout::Model qw(hyper_to_string);

sub esc ($s) {
    $s //= '';
    $s =~ s/&/&amp;/g; $s =~ s/</&lt;/g; $s =~ s/>/&gt;/g; $s =~ s/"/&quot;/g; $s =~ s/'/&#39;/g;
    return $s;
}

sub _bbox ($wells) {
    my ($x0, $x1, $y0, $y1) = (9**9**9, -9**9**9, 9**9**9, -9**9**9);
    for (@$wells) {
        $x0 = $_->{x} if $_->{x} < $x0; $x1 = $_->{x} if $_->{x} > $x1;
        $y0 = $_->{y} if $_->{y} < $y0; $y1 = $_->{y} if $_->{y} > $y1;
    }
    $x1 = $x0 + 1 if $x1 - $x0 < 1;
    $y1 = $y0 + 1 if $y1 - $y0 < 1;
    return ($x0, $x1, $y0, $y1);
}

sub _pex ($m, $v, $T) { return 1 - Phi((log($T) - $m) / sqrt $v) }

# Probability-of-exceedance surface at one depth on a grid.
sub surface ($post, $wells, $depth, $nx, $ny, $T) {
    my ($x0, $x1, $y0, $y1) = _bbox($wells);
    my @g;
    for my $j (0 .. $ny - 1) {
        for my $i (0 .. $nx - 1) {
            my $x = $x0 + ($i + 0.5) / $nx * ($x1 - $x0);
            my $y = $y1 - ($j + 0.5) / $ny * ($y1 - $y0);
            my ($m, $v) = $post->predict({ x => $x, y => $y, depth => $depth });
            $g[$j][$i] = _pex($m, $v, $T);
        }
    }
    return \@g;
}

sub text_map ($post, $wells, $pred, %o) {
    my ($nx, $ny) = ($o{cols} // 64, $o{rows} // 22);
    my $T     = $o{threshold} // 50;
    my $depth = $o{depth} // 30;
    my $cut   = $o{cut} // 1 / 6;
    my $g     = surface($post, $wells, $depth, $nx, $ny, $T);
    my @ch    = split //, ' .:-=+*#%@';
    my @rows  = map { [ map { $ch[ int($_ * 9.999) ] } @$_ ] } @$g;
    my ($x0, $x1, $y0, $y1) = _bbox($wells);
    my %plan = map { ($_->{well}{id} => 1) } @{ $o{picks} // [] };
    for my $w (@$wells) {
        my $i = int(($w->{x} - $x0) / ($x1 - $x0) * ($nx - 1e-9));
        my $j = int(($y1 - $w->{y}) / ($y1 - $y0) * ($ny - 1e-9));
        my ($m, $v) = @{ $pred->{$w} };
        my $p = _pex($m, $v, $T);
        my $c = $plan{ $w->{id} } ? '!' : $w->{test} eq 'none' ? '?' : $p > $cut ? 'X' : 'o';
        $c = lc $c if $w->{depth} >= 100 && $c =~ /[XO]/;
        $c = 'D' if $w->{depth} >= 100 && $c eq 'o';
        $rows[$j][$i] = $c;
    }
    my $out = sprintf "  P(As > %g ug/L) for a new well %g m deep;  %.0f m x %.0f m\n", $T, $depth, $x1 - $x0, $y1 - $y0;
    $out .= '  +' . ('-' x $nx) . "+\n";
    $out .= '  |' . join('', @$_) . "|\n" for @rows;
    $out .= '  +' . ('-' x $nx) . "+\n";
    $out .= "  shading ' .:-=+*#%\@' = 0..100%   o tested, likely safe   X tested, likely unsafe\n";
    $out .= "  D deep well, likely safe   x deep, likely unsafe   ? untested   ! test next\n";
    return $out;
}

sub check_text ($wells, $levels) {
    my %t;
    $t{ $_->{test} }++ for @$wells;
    my $deep = grep { $_->{depth} >= 100 } @$wells;
    my $hh = 0;
    $hh += $_->{users} for @$wells;
    my %lv;
    $lv{ $_->{result} }++ for grep { $_->{test} eq 'kit' } @$wells;
    my $s = sprintf "%d wells (%d deep, 100 m or more) serving %d households\n", scalar @$wells, $deep, $hh;
    $s .= sprintf "  tested by kit %d, by lab %d, painted spout %d; untested %d\n",
      map { $t{$_} // 0 } qw(kit lab spout none);
    if (%lv) {
        $s .= "  kit readings: " . join('  ', map { "$_:" . ($lv{$_} // 0) } @$levels) . "\n";
    }
    return $s;
}

sub fit_text ($fit, $se) {
    my $h = $fit->{hyper};
    my %lab = (sigma => 'field spread (ln units)', lh => 'sideways range (m)', lz => 'vertical range (m)',
        tau => 'well-to-well spread (ln)', sk => 'kit error (ln units)');
    my $s = "Fitted model (maximum a posteriori, EP evidence, $fit->{evals} evaluations)\n";
    for my $k (qw(sigma lh lz tau sk)) {
        my $f = $se && defined $se->{$k} ? sprintf('  x/ %.2f', exp($se->{$k})) : '';
        $s .= sprintf "  %-26s %9.3g%s\n", $lab{$k}, $h->{$k}, $f;
    }
    $s .= sprintf "  log evidence %.2f\n", $fit->{post}->logZ;
    if (my $v = $fit->{variogram}) {
        $s .= sprintf "  variogram start: nugget %.2f, partial sill %.2f, range %.0f m\n",
          $v->{nugget}, $v->{psill}, $v->{range};
    }
    $s .= "  (x/ = multiplicative 1-sd Laplace error)\n" if $se;
    $s .= "  reuse with: --hyper " . hyper_to_string($h) . "\n";
    return $s;
}

sub wells_text ($wells, $pred, $T, $limit = 25) {
    my @r = sort { $b->[1] <=> $a->[1] }
      map { [ $_, _pex(@{ $pred->{$_} }, $T), @{ $pred->{$_} } ] } grep { $_->{users} } @$wells;
    my $s = sprintf "%-8s %5s %5s %-6s %7s %9s %17s\n", 'well', 'depth', 'hh', 'test', 'result', "P(>$T)", 'median [90% int]';
    for my $r (@r[ 0 .. ($limit < @r ? $limit : @r) - 1 ]) {
        my ($w, $p, $m, $v) = @$r;
        my $sd = sqrt $v;
        my $res = $w->{test} eq 'none' ? '-' : $w->{censored} ? "<$w->{result}" : $w->{result};
        $s .= sprintf "%-8s %5.0f %5d %-6s %7s %8.0f%% %5.0f [%4.0f,%5.0f]\n", $w->{id}, $w->{depth},
          $w->{users}, $w->{test}, $res, 100 * $p, exp($m), exp($m - 1.6449 * $sd), exp($m + 1.6449 * $sd);
    }
    $s .= sprintf "(%d more)\n", @r - $limit if @r > $limit;
    return $s;
}

sub plan_text ($plan, $T) {
    my $s = sprintf "Next kit tests (value of information, threshold %g ug/L)\n", $T;
    $s .= sprintf "  expected misclassification loss now: %.2f household-equivalents\n", $plan->{loss_before};
    $s .= sprintf "  %-3s %-8s %5s %4s %8s %10s %10s %10s\n", '#', 'well', 'depth', 'hh', "P(>$T)", 'gain', 'exact one', 'cumulative';
    my $i = 0;
    for my $p (@{ $plan->{picks} }) {
        $s .= sprintf "  %-3d %-8s %5.0f %4d %7.0f%% %10.3f %10.3f %10.3f\n", ++$i, $p->{well}{id},
          $p->{well}{depth}, $p->{well}{users}, 100 * $p->{p_exceed}, $p->{gain}, $p->{exact_single}, $p->{cumulative};
    }
    $s .= "  gain = expected loss removed given the tests above it; exact one = this test alone,\n"
      . "  summed exactly over every colour the kit could show\n";
    return $s;
}

sub switch_text ($sw, $T) {
    my $s = sprintf "Switching plan: %d households, %d wells may receive\n", $sw->{households}, $sw->{receivers};
    $s .= sprintf "  mean expected arsenic drunk: %.1f -> %.1f ug/L\n", $sw->{mean_before}, $sw->{mean_after};
    $s .= sprintf "  %-8s -> %-8s %4s %6s %14s %12s\n", 'from', 'to', 'hh', 'metres', 'E[As] ug/L', "P(>$T) now";
    my $shown = 0;
    for my $m (@{ $sw->{moves} }) {
        if (++$shown > 30) { $s .= sprintf "  (%d smaller moves not shown)\n", @{ $sw->{moves} } - 30; last }
        $s .= sprintf "  %-8s -> %-8s %4d %6.0f %6.0f -> %4.0f %5.0f%% -> %2.0f%%\n", $m->{from}{id}, $m->{to}{id},
          $m->{households}, $m->{metres}, $m->{e_from}, $m->{e_to}, 100 * $m->{p_from}, 100 * $m->{p_to};
    }
    $s .= "  (no household gains enough by walking to a safer well)\n" unless @{ $sw->{moves} };
    return $s;
}

sub drill_text ($prof, $rec, $site, $T, $target) {
    my $s = '';
    if ($site) {
        $s .= sprintf "Best site for a new community well: (%.0f, %.0f), drill to %g m\n", $site->{x}, $site->{y}, $site->{depth};
        $s .= sprintf "  P(As <= %g) there %.0f%%; serves %d groups; expected benefit %.0f household-ug/L\n",
          $T, 100 * $site->{p_safe}, scalar @{ $site->{served} }, $site->{benefit};
    }
    $s .= sprintf "  %6s %9s %9s %21s\n", 'depth', "P(<=$T)", 'P(<=10)', 'median [90% interval]';
    for my $r (@$prof) {
        my $mark = $rec && $r->{depth} == $rec->{depth} ? '  <- shallowest at target' : '';
        my $bar  = '#' x int(20 * $r->{p_safe} + 0.5);
        $s .= sprintf "  %5gm %8.0f%% %8.0f%% %6.0f [%5.0f,%6.0f] %-20s%s\n", $r->{depth}, 100 * $r->{p_safe},
          100 * $r->{p_safe10}, $r->{median}, $r->{lo}, $r->{hi}, $bar, $mark;
    }
    $s .= sprintf "  no depth reaches %.0f%% here\n", 100 * $target unless $rec;
    return $s;
}

sub risk_text ($r, $label) {
    my $s = sprintf "%s (%d people, %d joint posterior draws; mean [90%% interval])\n", $label, $r->{people}, $r->{draws};
    $s .= sprintf "  people drinking above 50 ug/L   %7.0f [%5.0f, %5.0f]\n", @{ $r->{over50} }{qw(mean lo hi)};
    $s .= sprintf "  people drinking above 10 ug/L   %7.0f [%5.0f, %5.0f]\n", @{ $r->{over10} }{qw(mean lo hi)};
    $s .= sprintf "  mean concentration drunk (ug/L) %7.1f [%5.1f, %5.1f]\n", @{ $r->{mean_conc} }{qw(mean lo hi)};
    $s .= sprintf "  excess lifetime cancer cases    %7.2f [%5.2f, %5.2f]\n", @{ $r->{cases} }{qw(mean lo hi)};
    return $s;
}

sub validate_text ($v) {
    my $s = sprintf "Validation on %d synthetic villages (%d untested wells scored)\n\n", $v->{villages}, $v->{n_untested};
    $s .= "Calibration of P(As > 50) at untested wells\n";
    $s .= sprintf "  %-34s %7s %8s %7s %6s\n", 'method', 'Brier', 'log loss', 'ECE', 'AUC';
    my %name = (ep => 'Redspout (EP, censored likelihood)', plug => 'kriging readings as exact numbers',
        knn => 'vote of 3 nearest tested wells');
    for my $k (qw(ep plug knn)) {
        my $c = $v->{calibration}{$k};
        $s .= sprintf "  %-34s %7.3f %8.3f %7.3f %6.3f\n", $name{$k}, @$c{qw(brier logloss ece auc)};
    }
    $s .= sprintf "  90%% predictive intervals for ln As covered the truth %.1f%% of the time\n\n", 100 * $v->{coverage90};
    $s .= "Reliability (Redspout): predicted band -> observed rate\n";
    for my $r (@{ $v->{calibration}{ep}{reliability} }) {
        $s .= sprintf "  %3.0f-%3.0f%%  n=%4d  predicted %5.1f%%  observed %5.1f%%\n", 100 * $r->[0], 100 * $r->[1], $r->[2], 100 * $r->[3], 100 * $r->[4];
    }
    $s .= sprintf "\nRealised misclassification loss after %d kit tests (households; lower is better)\n", $v->{k};
    $s .= sprintf "  %-30s %8s %8s %18s\n", 'strategy', 'loss', '+-se', 'saved vs no tests';
    my %sn = (none => 'no further tests', voi => 'value of information (Redspout)', random => 'random wells',
        maxvar => 'most uncertain wells', heuristic => 'users x p(1-p)');
    for my $k (qw(none random maxvar heuristic voi)) {
        my $l = $v->{loss}{$k};
        $s .= sprintf "  %-30s %8.2f %8.2f %10.2f +- %4.2f\n", $sn{$k}, $l->{mean}, $l->{se}, $l->{saved}{mean}, $l->{saved}{se};
    }
    my $w = $v->{switch};
    $s .= "\nSwitching plan judged against the true concentrations\n";
    $s .= sprintf "  mean arsenic drunk      %6.1f -> %5.1f ug/L\n", $w->{before}{mean}, $w->{after}{mean};
    $s .= sprintf "  households above 50     %5.1f%% -> %4.1f%%\n", 100 * $w->{over_before}{mean}, 100 * $w->{over_after}{mean};
    return $s;
}

# ---------------------------------------------------------------- HTML ----

my $CSS = <<'CSS';
:root{--paper:#f1ece2;--paper2:#e8e1d3;--ink:#2b2825;--soft:#5d5850;--ash:#8b857a;--clay:#a4552f;--moss:#5f7348;--indigo:#3b4d63;--line:#cfc5b3}
@media (prefers-color-scheme:dark){:root{--paper:#1d1b18;--paper2:#26231f;--ink:#ece5d8;--soft:#bcb3a3;--ash:#8f887c;--clay:#d07a50;--moss:#9db27f;--indigo:#9fb3cc;--line:#3d3931}}
*{box-sizing:border-box}
html{-webkit-text-size-adjust:100%}
body{margin:0;background:var(--paper);color:var(--ink);font:17px/1.62 "Iowan Old Style","Palatino Linotype",Palatino,"Book Antiqua",Georgia,serif}
main{max-width:1060px;margin:0 auto;padding:40px 16px 80px}
header{display:grid;grid-template-columns:minmax(0,7fr) minmax(0,4fr);gap:28px;align-items:end;margin-bottom:46px}
h1{font-weight:400;font-size:clamp(2.2rem,6vw,3.6rem);line-height:1.05;margin:0;letter-spacing:.01em}
h1 span{color:var(--clay)}
h2{font-weight:400;font-size:1.45rem;margin:0 0 12px;letter-spacing:.02em}
.lede{color:var(--soft);margin:12px 0 0;max-width:36em}
.seal{justify-self:end;width:120px;height:120px}
.card{background:var(--paper2);padding:22px 22px 18px;margin:0 0 30px;border:1px solid var(--line);border-radius:255px 18px 225px 16px/16px 225px 18px 255px}
.grid{display:grid;grid-template-columns:minmax(0,3fr) minmax(0,2fr);gap:30px}
.stats{display:grid;grid-template-columns:repeat(auto-fit,minmax(150px,1fr));gap:14px;margin:0 0 30px}
.stat{padding:14px 16px;border-left:3px solid var(--clay);background:var(--paper2)}
.stat b{display:block;font-size:1.7rem;font-weight:400}
.stat small{color:var(--soft)}
.note{color:var(--soft);font-size:.92rem}
svg{display:block;width:100%;height:auto}
.tbl{overflow-x:auto}
table{border-collapse:collapse;width:100%;font-size:.93rem;font-variant-numeric:tabular-nums}
th{font-weight:400;color:var(--soft);text-align:left;border-bottom:1px solid var(--ash);padding:6px 8px}
td{padding:6px 8px;border-bottom:1px dotted var(--line)}
td.n{text-align:right;white-space:nowrap}
.legend{display:flex;flex-wrap:wrap;gap:10px 18px;font-size:.88rem;color:var(--soft);margin-top:10px}
.sw{display:inline-block;width:12px;height:12px;border-radius:50%;margin-right:6px;vertical-align:-1px}
.sw.r{background:var(--clay)}.sw.g{background:var(--moss)}.sw.u{border:2px dashed var(--ash)}.sw.t{border:2px solid var(--indigo)}
footer{color:var(--ash);font-size:.85rem;margin-top:50px;border-top:1px solid var(--line);padding-top:14px}
.svg-ink{fill:var(--ink)}.svg-soft{fill:var(--soft)}.stroke-ink{stroke:var(--ink)}.stroke-ash{stroke:var(--ash)}
.dot-r{fill:var(--clay)}.dot-g{fill:var(--moss)}.dot-u{fill:var(--paper);stroke:var(--ash);stroke-dasharray:2 2}
.ring-t{fill:none;stroke:var(--indigo);stroke-width:2.2}.arrow{stroke:var(--indigo);stroke-width:1.6;fill:none}
.star{fill:var(--indigo)}.curve{fill:none;stroke:var(--clay);stroke-width:2.4}.curve2{fill:none;stroke:var(--moss);stroke-width:2;stroke-dasharray:5 4}
.axis{stroke:var(--ash);stroke-width:1}.lbl{fill:var(--soft);font-size:11px;font-family:inherit}
@media (max-width:760px){header,.grid{grid-template-columns:minmax(0,1fr)}.seal{justify-self:start;width:84px;height:84px}main{padding-top:26px}}
CSS

sub _mix ($p) {    # moss (safe) -> sand -> clay (unsafe)
    my @a = (95, 115, 72);
    my @m = (214, 196, 160);
    my @b = (164, 85, 47);
    my @c = $p < 0.5
      ? map { $a[$_] + ($m[$_] - $a[$_]) * $p * 2 } 0 .. 2
      : map { $m[$_] + ($b[$_] - $m[$_]) * ($p - 0.5) * 2 } 0 .. 2;
    return sprintf '#%02x%02x%02x', map { int($_ + 0.5) } @c;
}

sub _map_svg ($d) {
    my ($wells, $pred, $T) = @$d{qw(wells pred threshold)};
    my ($x0, $x1, $y0, $y1) = _bbox($wells);
    my $pad = 0.04 * ($x1 - $x0 > $y1 - $y0 ? $x1 - $x0 : $y1 - $y0);
    ($x0, $x1, $y0, $y1) = ($x0 - $pad, $x1 + $pad, $y0 - $pad, $y1 + $pad);
    my $W = 640;
    my $H = int($W * ($y1 - $y0) / ($x1 - $x0) + 0.5);
    $H = 900 if $H > 900;
    $H = 200 if $H < 200;
    my $sx = sub ($x) { sprintf '%.1f', ($x - $x0) / ($x1 - $x0) * $W };
    my $sy = sub ($y) { sprintf '%.1f', ($y1 - $y) / ($y1 - $y0) * $H };
    my $g  = $d->{surface};
    my ($ny, $nx) = (scalar @$g, scalar @{ $g->[0] });
    my $cw = $W / $nx;
    my $ch = $H / $ny;
    my $s  = qq{<svg viewBox="0 0 $W $H" role="img" aria-label="Map of the chance that a new well is above $T micrograms per litre, with every well">};
    for my $j (0 .. $ny - 1) {
        for my $i (0 .. $nx - 1) {
            $s .= sprintf '<rect x="%.1f" y="%.1f" width="%.2f" height="%.2f" fill="%s" fill-opacity="0.55"/>',
              $i * $cw, $j * $ch, $cw + 0.3, $ch + 0.3, _mix($g->[$j][$i]);
        }
    }
    for my $m (@{ $d->{switch}{moves} }) {
        $s .= sprintf '<line class="arrow" x1="%s" y1="%s" x2="%s" y2="%s" marker-end="url(#ah)"/>',
          $sx->($m->{from}{x}), $sy->($m->{from}{y}), $sx->($m->{to}{x}), $sy->($m->{to}{y});
    }
    my %plan;
    my $k = 0;
    $plan{ $_->{well}{id} } = ++$k for @{ $d->{plan}{picks} };
    for my $w (@$wells) {
        my $p = _pex(@{ $pred->{$w} }, $T);
        my $r = 3 + 1.2 * sqrt($w->{users} || 1);
        my $cls = $w->{test} eq 'none' ? 'dot-u' : $p > $d->{cut} ? 'dot-r' : 'dot-g';
        my ($cx, $cy) = ($sx->($w->{x}), $sy->($w->{y}));
        if ($w->{depth} >= 100) {
            $s .= sprintf '<rect class="%s" x="%.1f" y="%.1f" width="%.1f" height="%.1f"><title>%s</title></rect>',
              $cls, $cx - $r, $cy - $r, 2 * $r, 2 * $r, esc(_tip($w, $p));
        }
        else {
            $s .= sprintf '<circle class="%s" cx="%s" cy="%s" r="%.1f"><title>%s</title></circle>', $cls, $cx, $cy, $r, esc(_tip($w, $p));
        }
        if (my $n = $plan{ $w->{id} }) {
            $s .= sprintf '<circle class="ring-t" cx="%s" cy="%s" r="%.1f"/><text class="lbl" x="%.1f" y="%.1f">%d</text>',
              $cx, $cy, $r + 4, $cx + $r + 5, $cy - $r - 2, $n;
        }
    }
    if (my $st = $d->{site}) {
        my ($cx, $cy) = ($sx->($st->{x}), $sy->($st->{y}));
        my @pt;
        for my $i (0 .. 9) {
            my $rr = $i % 2 ? 5 : 12;
            my $a  = -1.5708 + $i * 3.14159265 / 5;
            push @pt, sprintf '%.1f,%.1f', $cx + $rr * cos $a, $cy + $rr * sin $a;
        }
        $s .= sprintf '<polygon class="star" points="%s"><title>Proposed community well, %g m deep</title></polygon>', join(' ', @pt), $st->{depth};
    }
    my $bar = 100;    # scale bar of a round number of metres
    my $span = $x1 - $x0;
    for my $c (50, 100, 200, 250, 500, 1000, 2000, 5000) { $bar = $c if $c <= $span / 4 }
    my $bw = $bar / $span * $W;
    $s .= sprintf '<line class="axis stroke-ink" x1="16" y1="%d" x2="%.1f" y2="%d"/><text class="lbl" x="16" y="%d">%d m</text>',
      $H - 14, 16 + $bw, $H - 14, $H - 20, $bar;
    $s .= '<defs><marker id="ah" viewBox="0 0 10 10" refX="9" refY="5" markerWidth="6" markerHeight="6" orient="auto-start-reverse"><path d="M0,0L10,5L0,10z" class="star"/></marker></defs>';
    return $s . '</svg>';
}

sub _tip ($w, $p) {
    my $r = $w->{test} eq 'none' ? 'untested' : "$w->{test} $w->{result}" . ($w->{test} eq 'lab' ? ' ug/L' : '');
    return sprintf '%s, %g m, %d households, %s; P(above threshold) %.0f%%', $w->{id}, $w->{depth}, $w->{users}, $r, 100 * $p;
}

sub _profile_svg ($prof, $T) {
    my ($W, $H, $L, $B) = (420, 260, 44, 34);
    my $dmax = $prof->[-1]{depth};
    my $px = sub ($p) { $L + $p * ($W - $L - 12) };
    my $py = sub ($d) { 14 + $d / $dmax * ($H - 14 - $B) };
    my $s = qq{<svg viewBox="0 0 $W $H" role="img" aria-label="Chance of a safe well against drilling depth">};
    for my $t (0, 0.5, 1) {
        $s .= sprintf '<line class="axis" x1="%.1f" y1="14" x2="%.1f" y2="%d"/><text class="lbl" x="%.1f" y="%d">%d%%</text>',
          $px->($t), $px->($t), $H - $B, $px->($t) - 8, $H - $B + 16, 100 * $t;
    }
    for my $d (grep { $_ % 50 == 0 } map { $_->{depth} } @$prof) {
        $s .= sprintf '<text class="lbl" x="4" y="%.1f">%d m</text>', $py->($d) + 4, $d;
    }
    my $p1 = join ' ', map { sprintf '%.1f,%.1f', $px->($_->{p_safe}), $py->($_->{depth}) } @$prof;
    my $p2 = join ' ', map { sprintf '%.1f,%.1f', $px->($_->{p_safe10}), $py->($_->{depth}) } @$prof;
    $s .= qq{<polyline class="curve" points="$p1"/><polyline class="curve2" points="$p2"/>};
    $s .= sprintf '<text class="lbl" x="%d" y="%d">chance the water is at or below the limit, by depth</text>', $L, $H - 4;
    return $s . '</svg>';
}

sub html_report ($d) {
    my $T = $d->{threshold};
    my $r = $d->{risk};
    my $ra = $d->{risk_after};
    my $h = '';
    $h .= '<header><div><h1>Red<span>spout</span></h1>';
    $h .= sprintf '<p class="lede">Arsenic in %d tubewells serving %d households, read from %d field-kit, lab and spout records. Every number carries its uncertainty; the threshold is %g &micro;g/L.</p></div>',
      scalar @{ $d->{wells} }, $d->{households}, $d->{tested}, $T;
    $h .= '<svg class="seal" viewBox="0 0 100 100" aria-hidden="true"><circle cx="50" cy="52" r="40" class="dot-g" fill-opacity="0.25"/><path d="M38 20h24v14H54v30a4 4 0 0 1-8 0V34h-8z" class="dot-r"/><path d="M50 72c-6 9-6 13 0 15 6-2 6-6 0-15z" class="star"/></svg></header>';
    $h .= '<section class="stats">';
    $h .= sprintf '<div class="stat"><b>%.0f</b><small>people likely drinking above %g &micro;g/L now (90%%: %.0f&ndash;%.0f)</small></div>', @{ $r->{over50} }{qw(mean)}, 50, @{ $r->{over50} }{qw(lo hi)};
    $h .= sprintf '<div class="stat"><b>%.0f</b><small>after the switching plan (90%%: %.0f&ndash;%.0f)</small></div>', @{ $ra->{over50} }{qw(mean lo hi)} if $ra;
    $h .= sprintf '<div class="stat"><b>%d</b><small>kit tests suggested next</small></div>', scalar @{ $d->{plan}{picks} };
    $h .= sprintf '<div class="stat"><b>%g m</b><small>depth for a new community well</small></div>', $d->{site}{depth} if $d->{site};
    $h .= '</section>';
    $h .= '<section class="card"><h2>The village, read through the model</h2>';
    $h .= sprintf '<p class="note">Background: chance that a new well %g m deep would be above %g &micro;g/L (green unlikely, clay likely). Circles are shallow wells, squares deep ones; size is households served. Numbered rings are the next tests; arrows are suggested switches; the star is a proposed community well.</p>', $d->{depth}, $T;
    $h .= _map_svg($d);
    $h .= '<div class="legend"><span><i class="sw g"></i>likely safe</span><span><i class="sw r"></i>likely unsafe</span><span><i class="sw u"></i>untested</span><span><i class="sw t"></i>test next</span></div></section>';
    $h .= '<div class="grid"><section class="card"><h2>Where to test next</h2><div class="tbl"><table><tr><th>#</th><th>well</th><th>depth</th><th>households</th><th>P(above)</th><th>value</th></tr>';
    my $i = 0;
    for my $p (@{ $d->{plan}{picks} }) {
        $h .= sprintf '<tr><td>%d</td><td>%s</td><td class="n">%g m</td><td class="n">%d</td><td class="n">%.0f%%</td><td class="n">%.2f</td></tr>',
          ++$i, esc($p->{well}{id}), $p->{well}{depth}, $p->{well}{users}, 100 * $p->{p_exceed}, $p->{gain};
    }
    $h .= '</table></div><p class="note">Value: expected misclassified households avoided by that test, given the tests above it.</p></section>';
    if ($d->{site}) {
        $h .= '<section class="card"><h2>How deep to drill</h2>';
        $h .= _profile_svg($d->{site}{profile}, $T);
        $h .= sprintf '<p class="note">At the proposed site, solid: chance of %g &micro;g/L or less; dashed: chance of 10 or less. Shallowest depth reaching the target: %g m (%.0f%%).</p></section>', $T, $d->{site}{depth}, 100 * $d->{site}{p_safe};
    }
    $h .= '</div>';
    $h .= '<section class="card"><h2>Who could walk to a safer well</h2><div class="tbl"><table><tr><th>from</th><th>to</th><th>households</th><th>metres</th><th>expected &micro;g/L</th></tr>';
    my @mv = @{ $d->{switch}{moves} };
    my $more = @mv > 20 ? @mv - 20 : 0;
    splice @mv, 20 if $more;
    for my $m (@mv) {
        $h .= sprintf '<tr><td>%s</td><td>%s</td><td class="n">%d</td><td class="n">%.0f</td><td class="n">%.0f &rarr; %.0f</td></tr>',
          esc($m->{from}{id}), esc($m->{to}{id}), $m->{households}, $m->{metres}, $m->{e_from}, $m->{e_to};
    }
    $h .= '<tr><td colspan="5">No household gains enough by walking.</td></tr>' unless @{ $d->{switch}{moves} };
    $h .= sprintf '<tr><td colspan="5" class="note">and %d smaller moves (run <code>redspout switch</code> for all)</td></tr>', $more if $more;
    $h .= sprintf '</table></div><p class="note">Mean expected arsenic drunk: %.1f &rarr; %.1f &micro;g/L.</p></section>', $d->{switch}{mean_before}, $d->{switch}{mean_after};
    $h .= '<section class="card"><h2>Health burden, with error bars</h2><div class="tbl"><table><tr><th></th><th>now</th>' . ($ra ? '<th>after switching</th>' : '') . '</tr>';
    for ([ 'people above 50 &micro;g/L', 'over50', '%.0f' ], [ 'people above 10 &micro;g/L', 'over10', '%.0f' ],
        [ 'mean &micro;g/L drunk', 'mean_conc', '%.1f' ], [ 'excess lifetime cancer cases', 'cases', '%.2f' ]) {
        my ($lab, $k, $f) = @$_;
        $h .= "<tr><td>$lab</td>";
        for my $x ($r, $ra ? $ra : ()) {
            $h .= sprintf "<td class=\"n\">$f <span class=\"note\">($f&ndash;$f)</span></td>", @{ $x->{$k} }{qw(mean lo hi)};
        }
        $h .= '</tr>';
    }
    $h .= '</table></div><p class="note">Cancer cases use a linear slope factor that is a policy choice (see the README); treat them as a comparison between options, not a forecast.</p></section>';
    $h .= sprintf '<footer>Model: %s. Generated by redspout. A screening aid: confirm unsafe and switched-to wells with a laboratory test.</footer>', esc(hyper_to_string($d->{hyper}));
    my $hash = sha256_base64($CSS) . '=';
    my $csp  = "default-src 'none'; style-src 'sha256-$hash'; img-src 'none'; base-uri 'none'; form-action 'none'";
    return "<!doctype html>\n<html lang=\"en\"><head><meta charset=\"utf-8\">"
      . "<meta name=\"viewport\" content=\"width=device-width,initial-scale=1\">"
      . "<meta http-equiv=\"Content-Security-Policy\" content=\"$csp\">"
      . "<meta name=\"referrer\" content=\"no-referrer\"><title>Redspout report</title><style>$CSS</style></head>"
      . "<body><main>$h</main></body></html>\n";
}

1;
