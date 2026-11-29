<?php

declare(strict_types=1);

namespace Cutward;

/** Plain-text summary and a self-contained HTML page with plans and an offset map. */
final class Report
{
    private static function mm(float $v): string
    {
        if (is_infinite($v)) {
            return 'none';
        }
        $r = round($v, 1);
        return number_format($r, $r == floor($r) ? 0 : 1) . ' mm';
    }

    /**
     * Where to put the first tile: a lower-left tile corner in the bottom-left grid cell of the room.
     * @return array{0: float, 1: float}
     */
    public static function anchor(Layout $l): array
    {
        $g = $l->grid;
        [$bx0, $by0] = $l->room->bounds();
        $oy = $by0 + Optimizer::mod($l->oy - $by0, $g->py);
        $r = (int) round(($oy - $l->oy) / $g->py);
        $ox = $bx0 + Optimizer::mod($l->ox + $g->shift($r) - $bx0, $g->px);
        return [$ox, $oy];
    }

    /** @param array{best: Layout, score: float, naive: Layout, naiveScore: float, finalists: int} $plan */
    public static function text(Room $room, array $plan): string
    {
        $b = $plan['best'];
        $n = $plan['naive'];
        $g = $b->grid;
        [$ax, $ay] = self::anchor($b);
        $o = [];
        $o[] = sprintf('Cutward: %s  (%s x %s tile, %s joint, %s bond)', $room->name,
            self::num($room->tileW), self::num($room->tileH), self::mm($room->grout), $room->bond);
        $o[] = '';
        $o[] = 'Start the grid here';
        $o[] = sprintf('  Lay tiles %s along x%s', self::num($g->tw), $g->rotated ? ' (turned 90 degrees)' : '');
        $o[] = sprintf('  Put a tile\'s lower-left corner at x = %s, y = %s', self::mm($ax), self::mm($ay));
        $o[] = '';
        $o[] = sprintf('  %-28s %12s %12s', '', 'Cutward', 'from corner');
        $o[] = sprintf('  %-28s %12s %12s', 'Thinnest cut', self::mm($b->thinnest), self::mm($n->thinnest));
        $o[] = sprintf('  %-28s %12d %12d', 'Pieces under ' . self::mm($room->minCut), $b->under($room->minCut), $n->under($room->minCut));
        $o[] = sprintf('  %-28s %12d %12d', 'Tiles laid', $b->tiles, $n->tiles);
        $o[] = sprintf('  %-28s %12d %12d', 'Full tiles', $b->full, $n->full);
        $o[] = sprintf('  %-28s %12d %12d', 'Cut tiles', $b->cut, $n->cut);
        $o[] = sprintf('  %-28s %12d %12d', sprintf('To buy (+%s%% spare)', self::num($room->waste)), $b->toBuy(), $n->toBuy());
        $o[] = '';
        $o[] = 'Cut list (width x height, mm)';
        foreach ($b->cutList() as $size => $count) {
            $o[] = sprintf('  %4d  %s', $count, $size);
        }
        if (!$b->cutList()) {
            $o[] = '  no cuts at all';
        }
        if ($b->under($room->minCut) > 0) {
            $o[] = '';
            $o[] = 'No grid start avoids every piece under ' . self::mm($room->minCut) . ': try another bond, turning the tile, or a different tile size.';
        }
        return implode("\n", $o) . "\n";
    }

    private static function num(float $v): string
    {
        return rtrim(rtrim(number_format($v, 1, '.', ''), '0'), '.');
    }

    private static function e(string $s): string
    {
        return htmlspecialchars($s, ENT_QUOTES | ENT_SUBSTITUTE, 'UTF-8');
    }

    private static function plan(Layout $l, string $title, string $id): string
    {
        $room = $l->room;
        [$bx0, $by0, $bx1, $by1] = $room->bounds();
        $pad = 40;
        $w = $bx1 - $bx0;
        $h = $by1 - $by0;
        // y grows upwards in the room; flip it for SVG.
        $Y = fn (float $y): string => self::num($by1 - $y + $by0);
        $s = sprintf('<svg viewBox="%s %s %s %s" role="img" aria-labelledby="%s" class="plan">', self::num($bx0 - $pad), self::num($by0 - $pad), self::num($w + 2 * $pad), self::num($h + 2 * $pad), $id);
        $s .= '<title id="' . $id . '">' . self::e($title) . '</title>';
        $s .= sprintf('<defs><clipPath id="%s-c"><path d="%s" clip-rule="evenodd"/></clipPath><pattern id="%s-h" width="40" height="40" patternUnits="userSpaceOnUse" patternTransform="rotate(45)"><line x1="0" y1="0" x2="0" y2="40" class="hatch"/></pattern></defs>', $id, self::path($room, $Y), $id);
        $s .= sprintf('<path d="%s" class="floor" fill-rule="evenodd"/>', self::path($room, $Y));
        $s .= sprintf('<g clip-path="url(#%s-c)">', $id);
        foreach ($l->pieces as $p) {
            $class = $p['full'] ? 'full' : ($p['thin'] < $room->minCut - 1e-6 ? 'sliver' : ($p['thin'] < 2 * $room->minCut ? 'narrow' : 'cut'));
            $s .= sprintf('<rect x="%s" y="%s" width="%s" height="%s" class="%s"><title>%s</title></rect>',
                self::num($p['x0']), $Y($p['y1']), self::num($p['w']), self::num($p['h']), $class,
                self::e($p['full'] ? 'full tile' : sprintf('cut piece %d x %d mm, thinnest %d mm', round($p['w']), round($p['h']), round($p['thin']))));
        }
        $s .= '</g>';
        foreach ($room->obstacles as $o) {
            $s .= sprintf('<rect x="%s" y="%s" width="%s" height="%s" fill="url(#%s-h)" class="obst"/><text x="%s" y="%s" class="label">%s</text>',
                self::num($o['x0']), $Y($o['y1']), self::num($o['x1'] - $o['x0']), self::num($o['y1'] - $o['y0']), $id,
                self::num(($o['x0'] + $o['x1']) / 2), $Y(($o['y0'] + $o['y1']) / 2), self::e($o['name']));
        }
        $s .= sprintf('<path d="%s" class="wall"/>', self::path($room, $Y, false));
        [$ax, $ay] = self::anchor($l);
        $s .= sprintf('<circle cx="%s" cy="%s" r="%s" class="anchor"/>', self::num($ax), $Y($ay), self::num(max($w, $h) / 90));
        return $s . '</svg>';
    }

    private static function path(Room $room, callable $Y, bool $holes = true): string
    {
        $d = 'M' . implode(' L', array_map(fn ($p) => self::num($p[0]) . ' ' . $Y($p[1]), $room->outline)) . ' Z';
        if ($holes) {
            foreach ($room->obstacles as $o) {
                $d .= sprintf(' M%s %s H%s V%s H%s Z', self::num($o['x0']), $Y($o['y0']), self::num($o['x1']), $Y($o['y1']), self::num($o['x0']));
            }
        }
        return $d;
    }

    /** Smallest cut over one period of grid offsets, with the chosen and corner starts marked. */
    private static function heat(Room $room, Layout $best, Layout $naive): string
    {
        $g = $best->grid;
        $opt = new Optimizer($room);
        // Fixed 600 x 360 map; each square shows the best start inside it (3 x 3 samples),
        // so narrow good bands are not missed between sample points.
        $nx = 60;
        $ny = 36;
        $cw = 10.0;
        $ch = 10.0;
        $hgt = 360.0;
        $vals = [];
        $top = 0.0;
        for ($j = 0; $j < $ny; ++$j) {
            for ($i = 0; $i < $nx; ++$i) {
                $v = -1.0;
                for ($a = 0; $a < 3; ++$a) {
                    for ($b = 0; $b < 3; ++$b) {
                        $v = max($v, $opt->score($g, ($i + ($a + 0.5) / 3) * $g->px / $nx, ($j + ($b + 0.5) / 3) * $g->py / $ny));
                    }
                }
                $vals[$j][$i] = $v;
                $top = is_infinite($v) ? $top : max($top, $v);
            }
        }
        $top = max($top, $room->minCut, 1.0);
        $s = '<svg viewBox="-2 -2 604 364" class="heat" role="img" aria-labelledby="heat-t"><title id="heat-t">Thinnest cut for every grid start</title>';
        for ($j = 0; $j < $ny; ++$j) {
            for ($i = 0; $i < $nx; ++$i) {
                $v = $vals[$j][$i];
                $t = is_infinite($v) ? 1.0 : min(1.0, $v / $top);
                $fill = $v < $room->minCut
                    ? sprintf('hsl(8 %d%% %d%%)', 30 + (int) (40 * (1 - $t)), 62 - (int) (14 * (1 - $t)))
                    : sprintf('hsl(%d 55%% %d%%)', 150 + (int) (30 * $t), 62 - (int) (32 * $t));
                $s .= sprintf('<rect x="%s" y="%s" width="10.3" height="10.3" style="fill:%s"/>', self::num($i * $cw), self::num($hgt - ($j + 1) * $ch), $fill);
            }
        }
        $mark = function (float $ox, float $oy, string $cls) use ($g, $hgt): string {
            $x = Optimizer::mod($ox, $g->px) / $g->px * 600;
            $y = $hgt - Optimizer::mod($oy, $g->py) / $g->py * $hgt;
            return sprintf('<circle cx="%s" cy="%s" r="9" class="%s"/>', self::num($x), self::num($y), $cls);
        };
        $s .= $mark($best->ox, $best->oy, 'pick');
        if ($naive->grid->rotated === $g->rotated) {
            $oy = Optimizer::mod($naive->oy, $g->py);
            $r = (int) round(($naive->oy - $oy) / $g->py);
            $s .= $mark($naive->ox + $g->shift($r), $oy, 'naive');
        }
        return $s . '</svg>';
    }

    /** @param array{best: Layout, score: float, naive: Layout, naiveScore: float, finalists: int} $plan */
    public static function html(Room $room, array $plan): string
    {
        $b = $plan['best'];
        $n = $plan['naive'];
        [$ax, $ay] = self::anchor($b);
        $rows = '';
        foreach ($b->cutList() as $size => $count) {
            $rows .= '<tr><td>' . $count . '</td><td>' . self::e($size) . '</td></tr>';
        }
        $card = fn (string $k, string $v, string $sub) => '<div class="card"><div class="k">' . self::e($k) . '</div><div class="v">' . self::e($v) . '</div><div class="s">' . self::e($sub) . '</div></div>';
        $cards = $card('Thinnest cut', self::mm($b->thinnest), 'starting in the corner: ' . self::mm($n->thinnest))
            . $card('Tiles to buy', (string) $b->toBuy(), $b->tiles . ' laid + ' . self::num($room->waste) . '% spare')
            . $card('Cut tiles', (string) $b->cut, $b->full . ' full tiles')
            . $card('Under ' . self::mm($room->minCut), (string) $b->under($room->minCut), 'corner start: ' . $n->under($room->minCut));
        $title = self::e($room->name) . ' · Cutward';
        $css = <<<'CSS'
:root{--bg:#f6f4ef;--ink:#1f2328;--muted:#5b6168;--card:#fff;--line:#d9d4c7;--floor:#ece7dc;--full:#f3efe6;--cut:#7fb7a8;--narrow:#e0b45a;--sliver:#d0533f;--wall:#2b2f36;--accent:#1f7a6a}
@media (prefers-color-scheme:dark){:root{--bg:#15181c;--ink:#e8e6e1;--muted:#a3a8ae;--card:#1e2227;--line:#363c44;--floor:#252a30;--full:#2c3239;--cut:#3f8f7d;--narrow:#b88a2c;--sliver:#c2493a;--wall:#e8e6e1;--accent:#58c2ab}}
*{box-sizing:border-box}body{margin:0;background:var(--bg);color:var(--ink);font:16px/1.5 system-ui,-apple-system,"Segoe UI",sans-serif}
main{max-width:1080px;margin:0 auto;padding:24px 16px 48px}h1{font-size:1.7rem;margin:0 0 4px}h2{font-size:1.15rem;margin:32px 0 8px}
.lede{color:var(--muted);margin:0 0 20px}.cards{display:grid;grid-template-columns:repeat(auto-fit,minmax(200px,1fr));gap:12px}
.card{background:var(--card);border:1px solid var(--line);border-radius:12px;padding:14px 16px}.k{color:var(--muted);font-size:.85rem}.v{font-size:1.6rem;font-weight:650}.s{color:var(--muted);font-size:.85rem}
.start{background:var(--card);border-left:4px solid var(--accent);border-radius:8px;padding:12px 16px;margin:16px 0}
.plans{display:grid;grid-template-columns:repeat(auto-fit,minmax(300px,1fr));gap:16px}figure{margin:0;background:var(--card);border:1px solid var(--line);border-radius:12px;padding:12px}
figcaption{color:var(--muted);font-size:.9rem;margin-top:6px}svg{width:100%;height:auto;display:block}
.floor{fill:var(--floor)}.full{fill:var(--full);stroke:var(--line);stroke-width:2}.cut{fill:var(--cut);stroke:var(--line);stroke-width:2}.narrow{fill:var(--narrow);stroke:var(--line);stroke-width:2}.sliver{fill:var(--sliver);stroke:var(--line);stroke-width:2}
.wall{fill:none;stroke:var(--wall);stroke-width:14;stroke-linejoin:round}.obst{stroke:var(--wall);stroke-width:4}.hatch{stroke:var(--muted);stroke-width:6}
.label{font-size:90px;fill:var(--ink);text-anchor:middle;dominant-baseline:middle;paint-order:stroke;stroke:var(--card);stroke-width:14px}.anchor{fill:var(--accent);stroke:var(--card);stroke-width:8}
.pick{fill:none;stroke:#fff;stroke-width:4}.naive{fill:none;stroke:#111;stroke-width:4;stroke-dasharray:5 4}
.legend{display:flex;flex-wrap:wrap;gap:12px;font-size:.85rem;color:var(--muted);margin-top:8px}.sw{display:inline-block;width:12px;height:12px;border-radius:3px;margin-right:6px;vertical-align:-1px}
table{border-collapse:collapse;background:var(--card);border:1px solid var(--line);border-radius:12px;overflow:hidden;min-width:260px}td,th{padding:6px 14px;border-bottom:1px solid var(--line);text-align:left}th{color:var(--muted);font-weight:600}
.two{display:grid;grid-template-columns:repeat(auto-fit,minmax(280px,1fr));gap:24px;align-items:start}footer{color:var(--muted);font-size:.85rem;margin-top:36px}
CSS;
        return '<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">'
            . "<meta http-equiv=\"Content-Security-Policy\" content=\"default-src 'none'; style-src 'unsafe-inline'\">"
            . '<title>' . $title . '</title><style>' . $css . '</style></head><body><main>'
            . '<h1>' . self::e($room->name) . '</h1><p class="lede">' . self::e(sprintf('%s x %s mm tile, %s joint, %s bond. Where to start the grid so no piece is a sliver.', self::num($room->tileW), self::num($room->tileH), self::mm($room->grout), $room->bond)) . '</p>'
            . '<div class="cards">' . $cards . '</div>'
            . '<div class="start"><strong>Start here:</strong> ' . self::e(sprintf('lay tiles %s mm along x%s and put a tile\'s lower-left corner at x = %s, y = %s (the green dot).', self::num($b->grid->tw), $b->grid->rotated ? ' (turned 90°)' : '', self::mm($ax), self::mm($ay))) . '</div>'
            . '<h2>Floor plans</h2><div class="plans"><figure>' . self::plan($b, 'Cutward layout', 'p1') . '<figcaption>Cutward: thinnest cut ' . self::e(self::mm($b->thinnest)) . '</figcaption></figure>'
            . '<figure>' . self::plan($n, 'Starting with a full tile in the corner', 'p2') . '<figcaption>Full tile in the bottom-left corner: thinnest cut ' . self::e(self::mm($n->thinnest)) . '</figcaption></figure></div>'
            . '<div class="legend"><span><i class="sw" style="background:var(--full)"></i>full tile</span><span><i class="sw" style="background:var(--cut)"></i>cut</span><span><i class="sw" style="background:var(--narrow)"></i>narrow (under ' . self::e(self::mm(2 * $room->minCut)) . ')</span><span><i class="sw" style="background:var(--sliver)"></i>sliver (under ' . self::e(self::mm($room->minCut)) . ')</span></div>'
            . '<div class="two"><div><h2>Every possible start</h2>' . self::heat($room, $b, $n)
            . '<p class="lede">' . self::e(sprintf('Every grid start within one tile period: x offset 0 to %s mm across, y offset 0 to %s mm up. Green starts keep every wall cut at or above the minimum (darker is thicker); red ones leave a sliver. White ring: Cutward\'s pick. Dashed ring: a full tile in the corner.', self::num($b->grid->px), self::num($b->grid->py))) . '</p></div>'
            . '<div><h2>Cut list</h2><table><thead><tr><th>Count</th><th>Size (w x h, mm)</th></tr></thead><tbody>' . ($rows ?: '<tr><td colspan="2">no cuts</td></tr>') . '</tbody></table></div></div>'
            . '<footer>Made with Cutward. Measure your room twice: the plan is only as good as the outline you give it.</footer>'
            . '</main></body></html>' . "\n";
    }
}
