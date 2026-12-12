<?php

declare(strict_types=1);

namespace Venirescope;

/**
 * A single self-contained HTML page in a Victorian court-ledger style:
 * parchment, ruled double borders, small capitals, an engraved fleuron.
 * No scripts, no external requests: every chart is inline SVG, the only
 * stylesheet is pinned by a SHA-256 hash in the Content-Security-Policy.
 */
final class HtmlReport
{
    private const INK = '#2a1f17';
    private const RED = '#7b2121';
    private const GREEN = '#2e4b3c';
    private const BRASS = '#9c7a2f';
    private const FADE = '#d9c9a8';

    public static function e(string $s): string
    {
        return htmlspecialchars($s, ENT_QUOTES | ENT_SUBSTITUTE | ENT_HTML5, 'UTF-8');
    }

    private static function short(string $s, int $n): string
    {
        return mb_strlen($s) > $n ? mb_substr($s, 0, $n - 1) . '…' : $s;
    }

    private static function f(float $x, int $d = 1): string
    {
        return number_format($x, $d, '.', '');
    }

    /** @param array<string, mixed> $remedy */
    public static function render(Analysis $an, array $remedy): string
    {
        $c = $an->court;
        $css = self::css();
        $hash = base64_encode(hash('sha256', $css, true));
        $body = self::header($c)
            . self::summary($an)
            . self::funnelSection($an)
            . self::shapleySection($an)
            . self::panelSection($an)
            . self::remedySection($an, $remedy)
            . self::testsSection($an)
            . self::methodSection($an);
        return "<!doctype html>\n<html lang=\"en\">\n<head>\n<meta charset=\"utf-8\">\n"
            . "<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">\n"
            . "<meta http-equiv=\"Content-Security-Policy\" content=\"default-src 'none'; style-src 'sha256-$hash'; img-src 'none'; base-uri 'none'; form-action 'none'\">\n"
            . "<meta name=\"referrer\" content=\"no-referrer\">\n"
            . '<title>Venirescope — ' . self::e($c->name) . "</title>\n<style>$css</style>\n</head>\n<body>\n<main>\n$body\n"
            . "<footer>" . self::fleuron() . "<p>Prepared by Venirescope from the court's own funnel records. Synthetic examples are marked as such. This is statistical evidence, not legal advice.</p></footer>\n</main>\n</body>\n</html>\n";
    }

    private static function css(): string
    {
        return <<<'CSS'
:root{--paper:#f4ecd8;--paper2:#efe3c8;--ink:#2a1f17;--red:#7b2121;--green:#2e4b3c;--brass:#9c7a2f;--rule:#8a7a66}
*{box-sizing:border-box}
html{background:var(--paper)}
body{margin:0;background:var(--paper);color:var(--ink);font-family:"Iowan Old Style","Palatino Linotype",Palatino,"Book Antiqua",Georgia,serif;font-size:17px;line-height:1.55}
main{max-width:1080px;margin:0 auto;padding:28px 16px 48px}
header{border:6px double var(--ink);padding:22px 18px;text-align:center;background:var(--paper2)}
.kicker{font-variant:small-caps;letter-spacing:.18em;font-size:.85rem;margin:0;color:var(--red)}
h1{font-size:clamp(1.9rem,5vw,3.1rem);margin:.2em 0 .1em;font-weight:normal;letter-spacing:.04em;font-variant:small-caps}
.sub{font-style:italic;margin:0}
h2{font-variant:small-caps;font-weight:normal;letter-spacing:.08em;font-size:1.55rem;border-bottom:3px double var(--ink);padding-bottom:4px;margin:44px 0 8px}
h3{font-variant:small-caps;font-weight:normal;letter-spacing:.06em;margin:0 0 4px;font-size:1.15rem}
p{margin:.5em 0}
.lede::first-letter{float:left;font-size:3.4em;line-height:.85;padding:4px 8px 0 0;color:var(--red)}
.grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(250px,1fr));gap:14px;margin-top:12px}
.card{border:1px solid var(--rule);outline:3px double var(--rule);outline-offset:-7px;padding:16px 16px 12px;background:var(--paper2);min-width:0}
.big{font-size:2rem;margin:0;color:var(--red)}
.big.ok{color:var(--green)}
.note{font-size:.88rem;font-style:italic;color:#5a4a3a}
svg{width:100%;height:auto;display:block}
.wrap{overflow-x:auto;margin:10px 0;border-top:1px solid var(--ink);border-bottom:1px solid var(--ink)}
table{border-collapse:collapse;width:100%;font-size:.92rem;font-variant-numeric:tabular-nums}
th{font-variant:small-caps;font-weight:normal;letter-spacing:.05em;text-align:right;padding:6px 8px;border-bottom:1px solid var(--ink);white-space:nowrap}
td{padding:5px 8px;text-align:right;border-bottom:1px dotted var(--rule);white-space:nowrap}
th:first-child,td:first-child{text-align:left}
tr.hl td{background:#e8d9b6}
footer{margin-top:48px;text-align:center;font-size:.85rem;font-style:italic}
footer svg{max-width:220px;margin:0 auto 6px}
header svg{max-width:380px;margin:8px auto}
svg.plan{max-width:620px;margin:0 auto}
h3.sep{margin-top:28px}
.legend{font-size:.85rem;margin:4px 0 0}
.sw{display:inline-block;width:12px;height:12px;border:1px solid var(--ink);vertical-align:-1px;margin:0 4px 0 10px}
.sw.r{background:var(--red)}.sw.g{background:var(--green)}.sw.b{background:var(--brass)}.sw.f{background:#d9c9a8}.sw.i{background:var(--ink);border-radius:50%}
@media (max-width:520px){body{font-size:16px}header{padding:16px 10px}.card{padding:14px 12px 10px}}
@media print{body{background:#fff}.card{break-inside:avoid}}
CSS;
    }

    private static function fleuron(): string
    {
        $i = self::INK;
        return "<svg viewBox=\"0 0 240 28\" role=\"img\" aria-label=\"ornament\"><g fill=\"none\" stroke=\"$i\" stroke-width=\"1.2\">"
            . '<path d="M10 14 H92"/><path d="M148 14 H230"/>'
            . '<path d="M92 14 C100 2,110 2,112 10 C113 15,106 17,104 13"/>'
            . '<path d="M148 14 C140 26,130 26,128 18 C127 13,134 11,136 15"/>'
            . '<path d="M92 14 C100 26,110 26,112 18"/><path d="M148 14 C140 2,130 2,128 10"/>'
            . "</g><path d=\"M120 5 L127 14 L120 23 L113 14 Z\" fill=\"" . self::RED . '"/>'
            . "<circle cx=\"10\" cy=\"14\" r=\"2\" fill=\"$i\"/><circle cx=\"230\" cy=\"14\" r=\"2\" fill=\"$i\"/></svg>";
    }

    private static function header(Court $c): string
    {
        return '<header><p class="kicker">A statistical ledger of the jury summons</p><h1>Venirescope</h1>'
            . '<p class="sub">' . self::e($c->name) . '</p>' . self::fleuron()
            . sprintf('<p class="note">%d terms · %d areas · %d groups · stages: summons, %s</p>', count($c->terms), $c->areaCount(), $c->groupCount(), self::e(implode(', ', $c->stages)))
            . '</header>';
    }

    private static function summary(Analysis $an): string
    {
        $c = $an->court;
        $out = '<h2>The verdict of the figures</h2><p class="lede">Every group\'s share of the people who finally appear for jury service, divided by its share of the adults eligible to serve. A ratio of one is a fair cross-section; the bars show the 90% credible interval, widened for term-to-term variation.</p><div class="grid">';
        foreach ($an->model() as $m) {
            $rr = (float) $m['rr'];
            $lo = (float) $m['rr_lo'];
            $hi = (float) $m['rr_hi'];
            $ok = $lo <= 1.0 && $hi >= 1.0;
            $out .= '<div class="card"><h3>' . self::e((string) $m['group']) . '</h3>'
                . '<p class="big' . ($ok ? ' ok' : '') . '">' . self::f($rr, 2) . '×</p>'
                . self::scale($lo, $rr, $hi)
                . '<p class="note">' . self::e(TextReport::verdict($lo, $hi)) . '; eligible ' . self::f(100 * (float) $m['population_share']) . '%, jurors ' . self::f(100 * (float) $m['model_share']) . '%</p></div>';
        }
        return $out . '</div>';
    }

    private static function scale(float $lo, float $mid, float $hi): string
    {
        $x = static fn (float $v): float => 10 + 280 * (max(0.4, min(1.6, $v)) - 0.4) / 1.2;
        $s = '<svg viewBox="0 0 300 46" role="img" aria-label="ratio ' . self::f($mid, 2) . ', interval ' . self::f($lo, 2) . ' to ' . self::f($hi, 2) . '">';
        $s .= '<line x1="10" y1="22" x2="290" y2="22" stroke="' . self::INK . '" stroke-width="1"/>';
        foreach ([0.4, 0.7, 1.0, 1.3, 1.6] as $t) {
            $s .= '<line x1="' . self::f($x($t)) . '" y1="18" x2="' . self::f($x($t)) . '" y2="26" stroke="' . self::INK . '"/>';
            $s .= '<text x="' . self::f($x($t)) . '" y="42" font-size="11" text-anchor="middle" fill="' . self::INK . '">' . self::f($t, 1) . '</text>';
        }
        $s .= '<line x1="' . self::f($x(1.0)) . '" y1="4" x2="' . self::f($x(1.0)) . '" y2="30" stroke="' . self::BRASS . '" stroke-dasharray="3 2"/>';
        $s .= '<rect x="' . self::f($x($lo)) . '" y="16" width="' . self::f(max(2.0, $x($hi) - $x($lo))) . '" height="12" fill="' . self::RED . '" fill-opacity="0.35" stroke="' . self::RED . '"/>';
        $s .= '<path d="M' . self::f($x($mid)) . ' 12 l5 10 l-5 10 l-5 -10 z" fill="' . self::RED . '"/>';
        return $s . '</svg>';
    }

    private static function funnelSection(Analysis $an): string
    {
        $c = $an->court;
        $lv = $an->levels();
        $pi = $c->popShares();
        $labels = array_merge(['summoned'], $c->stages);
        $L = count($labels);
        $out = '<h2>The funnel, stage by stage</h2><p>Each panel follows one group from the eligible population to the jury room: the ratio of its share at that point to its share of eligible adults. Dots are the court\'s raw counts; the line and band are the fitted model with its 90% interval.</p><div class="grid">';
        foreach ($c->groups as $g => $name) {
            $vals = [];
            for ($l = 0; $l < $L; ++$l) {
                $vals[] = $lv['lo'][$l][$g] / $pi[$g];
                $vals[] = $lv['hi'][$l][$g] / $pi[$g];
                $vals[] = $lv['observed'][$l][$g] / $pi[$g];
            }
            $ymin = min(0.8, floor(min($vals) * 10) / 10);
            $ymax = max(1.2, ceil(max($vals) * 10) / 10);
            $W = 320;
            $H = 230;
            $x = static fn (int $l): float => 70 + ($W - 86) * ($L > 1 ? $l / ($L - 1) : 0.5);
            $y = static fn (float $v): float => 14 + ($H - 94) * (1 - ($v - $ymin) / ($ymax - $ymin));
            $s = "<svg viewBox=\"0 0 $W $H\" role=\"img\" aria-label=\"" . self::e($name) . ' share ratio by stage">';
            foreach ([$ymin, 1.0, $ymax] as $t) {
                $s .= '<text x="62" y="' . self::f($y($t) + 4) . '" font-size="12" text-anchor="end" fill="' . self::INK . '">' . self::f($t, 1) . '</text>';
            }
            $s .= '<line x1="70" x2="' . ($W - 16) . '" y1="' . self::f($y(1.0)) . '" y2="' . self::f($y(1.0)) . '" stroke="' . self::BRASS . '" stroke-dasharray="4 3"/>';
            $band = 'M';
            for ($l = 0; $l < $L; ++$l) {
                $band .= self::f($x($l)) . ' ' . self::f($y($lv['hi'][$l][$g] / $pi[$g])) . ' L';
            }
            for ($l = $L - 1; $l >= 0; --$l) {
                $band .= self::f($x($l)) . ' ' . self::f($y($lv['lo'][$l][$g] / $pi[$g])) . ($l > 0 ? ' L' : ' Z');
            }
            $s .= '<path d="' . $band . '" fill="' . self::RED . '" fill-opacity="0.18"/>';
            $line = '';
            for ($l = 0; $l < $L; ++$l) {
                $line .= ($l === 0 ? 'M' : ' L') . self::f($x($l)) . ' ' . self::f($y($lv['model'][$l][$g] / $pi[$g]));
            }
            $s .= '<path d="' . $line . '" fill="none" stroke="' . self::RED . '" stroke-width="2"/>';
            for ($l = 0; $l < $L; ++$l) {
                $s .= '<circle cx="' . self::f($x($l)) . '" cy="' . self::f($y($lv['observed'][$l][$g] / $pi[$g])) . '" r="3.2" fill="' . self::INK . '"/>';
                $s .= '<text transform="translate(' . self::f($x($l) + 4) . ' ' . ($H - 70) . ') rotate(-45)" font-size="12" text-anchor="end" fill="' . self::INK . '">' . self::e($labels[$l]) . '</text>';
            }
            $s .= '</svg>';
            $out .= '<div class="card"><h3>' . self::e($name) . '</h3>' . $s . '</div>';
        }
        return $out . '</div><p class="legend"><span class="sw r"></span>model ratio and 90% band<span class="sw b"></span>fair (ratio 1)<span class="sw i"></span>raw counts</p>';
    }

    private static function shapleySection(Analysis $an): string
    {
        $c = $an->court;
        $sh = $an->shapley();
        $model = $an->model();
        $max = 0.02;
        foreach ($sh['lo'] as $i => $row) {
            foreach ($row as $g => $v) {
                $max = max($max, abs($v), abs($sh['hi'][$i][$g]));
            }
        }
        foreach ($model as $m) {
            $max = max($max, abs(log((float) $m['rr'])));
        }
        $out = '<h2>Where each group is lost</h2><p>The gap is shared out between the stages by the Shapley value: each stage gets its average effect over every order in which the stages could have been made fair. The shares add up exactly to the whole gap (in log units; −0.10 is about a 10% shortfall). Whiskers are 90% intervals.</p><div class="grid">';
        $n = count($sh['players']);
        foreach ($c->groups as $g => $name) {
            $W = 320;
            $rowH = 26;
            $H = 30 + $rowH * ($n + 1);
            $x = static fn (float $v): float => 215 + 98 * $v / $max;
            $s = "<svg viewBox=\"0 0 $W $H\" role=\"img\" aria-label=\"" . self::e($name) . ' stage shares">';
            $s .= '<line x1="215" x2="215" y1="6" y2="' . ($H - 18) . '" stroke="' . self::INK . '"/>';
            foreach ($sh['players'] as $i => $p) {
                $v = $sh['phi'][$i][$g];
                $yy = 14 + $rowH * $i;
                $x0 = min($x(0), $x($v));
                $s .= '<text x="4" y="' . ($yy + 13) . '" font-size="12" fill="' . self::INK . '">' . self::e($p) . '</text>';
                $s .= '<rect x="' . self::f($x0) . '" y="' . $yy . '" width="' . self::f(max(1.0, abs($x($v) - $x(0)))) . '" height="16" fill="' . ($v < 0 ? self::RED : self::GREEN) . '"/>';
                $s .= '<line x1="' . self::f($x($sh['lo'][$i][$g])) . '" x2="' . self::f($x($sh['hi'][$i][$g])) . '" y1="' . ($yy + 8) . '" y2="' . ($yy + 8) . '" stroke="' . self::INK . '" stroke-width="1.2"/>';
            }
            $tot = log((float) $model[$g]['rr']);
            $yy = 14 + $rowH * $n;
            $x0 = min($x(0), $x($tot));
            $s .= '<text x="4" y="' . ($yy + 13) . '" font-size="12" font-style="italic" fill="' . self::INK . '">total</text>';
            $s .= '<rect x="' . self::f($x0) . '" y="' . $yy . '" width="' . self::f(max(1.0, abs($x($tot) - $x(0)))) . '" height="16" fill="none" stroke="' . self::INK . '" stroke-width="1.5"/>';
            $s .= '<text x="' . ($W - 4) . '" y="' . ($H - 4) . '" font-size="11" text-anchor="end" fill="' . self::INK . '">ln ratio ' . sprintf('%+.3f', $tot) . '</text>';
            $out .= '<div class="card"><h3>' . self::e($name) . '</h3>' . $s . '</svg></div>';
        }
        $out .= '</div><p class="legend"><span class="sw r"></span>pushes the share down<span class="sw g"></span>pushes it up</p>';
        $sp = $an->shapleySplit();
        $out .= '<h3 class="sep">Group or geography?</h3><p>Each stage split into two players: its <em>group</em> part (people of different groups in the same area passing at different rates) and its <em>area</em> part (some areas losing more people, and those areas\' mix).</p>';
        $rows = '';
        foreach ($sp['players'] as $i => $p) {
            $rows .= '<tr><td>' . self::e($p) . '</td>';
            foreach ($c->groups as $g => $_) {
                $rows .= '<td>' . sprintf('%+.3f', $sp['phi'][$i][$g]) . ($sp['se'] !== null ? sprintf(' ±%.3f', $sp['se'][$i][$g]) : '') . '</td>';
            }
            $rows .= '</tr>';
        }
        $head = '<th>player</th>' . implode('', array_map(static fn (string $g): string => '<th>' . self::e($g) . '</th>', $c->groups));
        return $out . "<div class=\"wrap\"><table><thead><tr>$head</tr></thead><tbody>$rows</tbody></table></div>";
    }

    private static function panelSection(Analysis $an): string
    {
        $c = $an->court;
        $out = '<h2>On the jury itself</h2><p>The chance that a jury of ' . $c->jury . ' drawn from this court\'s appearing jurors has 0, 1, 2… members of each group, against a jury drawn fairly from the eligible population. The uncertainty in the court\'s figures is folded in.</p><div class="grid">';
        foreach ($an->panels() as $p) {
            $kmax = 0;
            foreach ($p['jury'] as $k => $v) {
                if ($v > 0.004 || $p['jury_fair'][$k] > 0.004) {
                    $kmax = $k;
                }
            }
            $kmax = max(3, $kmax);
            $W = 320;
            $H = 170;
            $bw = ($W - 30) / ($kmax + 1);
            $max = max(max($p['jury']), max($p['jury_fair']));
            $s = "<svg viewBox=\"0 0 $W $H\" role=\"img\" aria-label=\"" . self::e((string) $p['group']) . ' members on a jury">';
            $s .= '<line x1="20" x2="' . ($W - 10) . '" y1="' . ($H - 24) . '" y2="' . ($H - 24) . '" stroke="' . self::INK . '"/>';
            for ($k = 0; $k <= $kmax; ++$k) {
                $x0 = 20 + $k * $bw;
                $h1 = ($H - 40) * $p['jury'][$k] / $max;
                $h2 = ($H - 40) * $p['jury_fair'][$k] / $max;
                $s .= '<rect x="' . self::f($x0 + 2) . '" y="' . self::f($H - 24 - $h1) . '" width="' . self::f($bw / 2 - 2) . '" height="' . self::f($h1) . '" fill="' . self::RED . '"/>';
                $s .= '<rect x="' . self::f($x0 + $bw / 2) . '" y="' . self::f($H - 24 - $h2) . '" width="' . self::f($bw / 2 - 2) . '" height="' . self::f($h2) . '" fill="' . self::FADE . '" stroke="' . self::INK . '" stroke-width="0.6"/>';
                $s .= '<text x="' . self::f($x0 + $bw / 2) . '" y="' . ($H - 8) . '" font-size="13" text-anchor="middle" fill="' . self::INK . '">' . $k . '</text>';
            }
            $s .= '</svg>';
            $out .= '<div class="card"><h3>' . self::e((string) $p['group']) . '</h3>' . $s
                . '<p class="note">No member on the jury: ' . self::f(100 * $p['jury'][0]) . '% here, ' . self::f(100 * $p['jury_fair'][0]) . '% if fair. Expected on a venire of ' . $c->venire . ': ' . self::f(Disparity::pmfMean($p['venire'])) . ' (fair ' . self::f(Disparity::pmfMean($p['venire_fair'])) . ').</p></div>';
        }
        return $out . '</div><p class="legend"><span class="sw r"></span>this court<span class="sw f"></span>a fair draw</p>';
    }

    /** @param array<string, mixed> $r */
    private static function remedySection(Analysis $an, array $r): string
    {
        $c = $an->court;
        $plans = $r['plans'];
        $max = 1.0;
        foreach ($plans as $p) {
            $max = max($max, max($p['x']));
        }
        $A = $c->areaCount();
        $W = 360;
        $rowH = 32;
        $H = 20 + $rowH * $A;
        $s = "<svg class=\"plan\" viewBox=\"0 0 $W $H\" role=\"img\" aria-label=\"summonses per area\">";
        foreach ($c->areas as $a => $name) {
            $yy = 10 + $rowH * $a;
            $s .= '<text x="4" y="' . ($yy + 16) . '" font-size="12" fill="' . self::INK . '">' . self::e(self::short(str_replace('_', ' ', $name), 14)) . '</text>';
            $w1 = 185 * $plans['status quo']['x'][$a] / $max;
            $w2 = 185 * $plans['optimised']['x'][$a] / $max;
            $s .= '<rect x="105" y="' . $yy . '" width="' . self::f($w1) . '" height="11" fill="' . self::FADE . '" stroke="' . self::INK . '" stroke-width="0.6"/>';
            $s .= '<rect x="105" y="' . ($yy + 12) . '" width="' . self::f($w2) . '" height="11" fill="' . self::GREEN . '"/>';
            $s .= '<text x="' . self::f(109 + max($w1, $w2)) . '" y="' . ($yy + 21) . '" font-size="12" fill="' . self::INK . '">' . number_format($plans['optimised']['x'][$a]) . '</text>';
        }
        $s .= '</svg>';
        $out = '<h2>A summons plan</h2><p>Where to send ' . number_format($r['budget']) . ' summonses a term, area by area, so the ' . number_format($r['jurors']) . ' jurors needed each term look like the community. The plan minimises the expected χ² distance of every group\'s jurors from its fair quota over the posterior draws — a convex quadratic solved exactly, then rounded to whole summonses. Only areas are targeted, never people by group.</p>';
        $out .= '<div class="card">' . $s . '<p class="legend"><span class="sw f"></span>status quo<span class="sw g"></span>optimised plan</p></div>';
        $head = '<th>plan</th><th>summonses</th><th>jurors</th>' . implode('', array_map(static fn (string $g): string => '<th>' . self::e($g) . '</th>', $c->groups)) . '<th>χ² loss</th>';
        $pi = $c->popShares();
        $rows = '<tr class="hl"><td>eligible</td><td></td><td></td>' . implode('', array_map(static fn (float $x): string => '<td>' . self::f(100 * $x) . '%</td>', $pi)) . '<td></td></tr>';
        foreach ($plans as $name => $p) {
            $rows .= '<tr><td>' . self::e((string) $name) . '</td><td>' . number_format($p['used']) . '</td><td>' . number_format($p['outcome']['total']) . '</td>';
            foreach ($c->groups as $g => $_) {
                $rows .= '<td>' . self::f(100 * $p['outcome']['share'][$g]) . '% <span class="note">(' . self::f(100 * $p['outcome']['share_lo'][$g], 0) . '–' . self::f(100 * $p['outcome']['share_hi'][$g], 0) . ')</span></td>';
            }
            $rows .= '<td>' . self::f($p['loss'], 2) . '</td></tr>';
        }
        return $out . "<div class=\"wrap\"><table><thead><tr>$head</tr></thead><tbody>$rows</tbody></table></div><p class=\"note\">Check any plan against your jurisdiction's jury statute before use.</p>";
    }

    private static function testsSection(Analysis $an): string
    {
        $out = '<h2>The customary tests</h2><p>Absolute and comparative disparity, the Castaneda standard-deviation test and the exact binomial tail treat every juror as an independent coin flip. Courts\' figures move together from term to term, so the quasi-likelihood column divides the z-score by the square root of the observed dispersion φ.</p>';
        $rows = '';
        foreach ($an->classical() as $r) {
            $rows .= '<tr><td>' . self::e((string) $r['group']) . '</td><td>' . self::f(100 * (float) $r['population_share']) . '%</td><td>' . self::f(100 * (float) $r['juror_share']) . '%</td><td>' . self::f(100 * (float) $r['absolute_disparity']) . '%</td><td>' . self::f(100 * (float) $r['comparative_disparity'], 0) . '%</td><td>' . self::f((float) $r['sd_z'], 2) . '</td><td>' . self::e(TextReport::pval(min((float) $r['p_exact_under'], (float) $r['p_exact_over']))) . '</td><td>' . self::f((float) $r['dispersion'], 1) . '</td><td>' . self::f((float) $r['quasi_z'], 2) . '</td><td>' . self::e(TextReport::pval((float) $r['p_quasi'])) . '</td></tr>';
        }
        return $out . '<div class="wrap"><table><thead><tr><th>group</th><th>eligible</th><th>jurors</th><th>abs. disp.</th><th>comp. disp.</th><th>SD z</th><th>exact p</th><th>φ</th><th>quasi z</th><th>quasi p</th></tr></thead><tbody>' . $rows . '</tbody></table></div>';
    }

    private static function methodSection(Analysis $an): string
    {
        $rows = '';
        foreach ($an->fit->fits as $i => $f) {
            $rows .= '<tr><td>' . self::e($an->court->stages[$i]) . '</td><td>' . $f->nObs . '</td><td>' . ($f->isBinomial() ? 'binomial' : 'κ = ' . self::f($f->kappa, 0)) . '</td><td>' . self::e(TextReport::pval($f->pOverdispersion)) . '</td><td>' . self::f($f->designEffect, 2) . '</td></tr>';
        }
        return '<h2>Method</h2><p>Each stage is a beta-binomial logistic model with group and area effects, fitted by damped Newton to the posterior mode; its overdispersion κ is chosen by profile likelihood and tested against the binomial on the boundary (½χ²₀ + ½χ²₁). Uncertainty comes from a Laplace approximation, inflated by a cluster-robust design effect so a bad term that moves every area at once is not mistaken for evidence. Summons rates have Jeffreys Gamma posteriors widened by the term-to-term dispersion. ' . count($an->draws) . ' posterior draws carry the uncertainty into every figure above.</p>'
            . '<div class="wrap"><table><thead><tr><th>stage</th><th>cells</th><th>overdispersion</th><th>p (vs binomial)</th><th>design effect</th></tr></thead><tbody>' . $rows . '</tbody></table></div>';
    }
}
