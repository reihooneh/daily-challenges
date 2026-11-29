<?php

declare(strict_types=1);

namespace Cutward;

/**
 * Lays the grid for real: clips every tile against the floor (outline minus
 * obstacles) and measures every piece, including notched ones and pieces cut on
 * two sides, which the wall-by-wall optimiser cannot see.
 */
final class Layout
{
    /** @var list<array{x0: float, y0: float, x1: float, y1: float, w: float, h: float, thin: float, area: float, notched: bool, full: bool}> */
    public array $pieces = [];
    public int $tiles = 0;
    public int $full = 0;
    public int $cut = 0;
    public float $thinnest = INF;

    public function __construct(public Room $room, public Grid $grid, public float $ox, public float $oy)
    {
        $g = $grid;
        [$bx0, $by0, $bx1, $by1] = $room->bounds();
        $xsAll = array_merge(array_column($room->outline, 0), array_column($room->obstacles, 'x0'), array_column($room->obstacles, 'x1'));
        $ysAll = array_merge(array_column($room->outline, 1), array_column($room->obstacles, 'y0'), array_column($room->obstacles, 'y1'));
        $xsAll = array_values(array_unique($xsAll));
        $ysAll = array_values(array_unique($ysAll));
        $r0 = (int) floor(($by0 - $oy - $g->th) / $g->py);
        $r1 = (int) ceil(($by1 - $oy) / $g->py);
        for ($r = $r0; $r <= $r1; ++$r) {
            $ty0 = $oy + $r * $g->py;
            $ty1 = $ty0 + $g->th;
            if ($ty1 <= $by0 || $ty0 >= $by1) {
                continue;
            }
            $oxr = $ox + $g->shift($r);
            $c0 = (int) floor(($bx0 - $oxr - $g->tw) / $g->px);
            $c1 = (int) ceil(($bx1 - $oxr) / $g->px);
            for ($c = $c0; $c <= $c1; ++$c) {
                $tx0 = $oxr + $c * $g->px;
                $tx1 = $tx0 + $g->tw;
                if ($tx1 <= $bx0 || $tx0 >= $bx1) {
                    continue;
                }
                $this->clip($tx0, $ty0, $tx1, $ty1, $xsAll, $ysAll);
            }
        }
    }

    /**
     * @param list<float> $xsAll
     * @param list<float> $ysAll
     */
    private function clip(float $tx0, float $ty0, float $tx1, float $ty1, array $xsAll, array $ysAll): void
    {
        $xs = [$tx0, $tx1];
        foreach ($xsAll as $x) {
            if ($x > $tx0 && $x < $tx1) {
                $xs[] = $x;
            }
        }
        $ys = [$ty0, $ty1];
        foreach ($ysAll as $y) {
            if ($y > $ty0 && $y < $ty1) {
                $ys[] = $y;
            }
        }
        sort($xs);
        sort($ys);
        $nx = count($xs) - 1;
        $ny = count($ys) - 1;
        $in = [];
        $count = 0;
        for ($j = 0; $j < $ny; ++$j) {
            for ($i = 0; $i < $nx; ++$i) {
                $in[$j][$i] = $this->room->isFloor(($xs[$i] + $xs[$i + 1]) / 2, ($ys[$j] + $ys[$j + 1]) / 2);
                $count += $in[$j][$i] ? 1 : 0;
            }
        }
        if ($count === 0) {
            return;
        }
        ++$this->tiles;
        if ($count === $nx * $ny) {
            ++$this->full;
            $this->pieces[] = ['x0' => $tx0, 'y0' => $ty0, 'x1' => $tx1, 'y1' => $ty1, 'w' => $tx1 - $tx0, 'h' => $ty1 - $ty0,
                'thin' => min($tx1 - $tx0, $ty1 - $ty0), 'area' => ($tx1 - $tx0) * ($ty1 - $ty0), 'notched' => false, 'full' => true];
            return;
        }
        ++$this->cut;
        // Connected pieces of floor inside this tile.
        $seen = [];
        for ($j = 0; $j < $ny; ++$j) {
            for ($i = 0; $i < $nx; ++$i) {
                if (!$in[$j][$i] || isset($seen[$j][$i])) {
                    continue;
                }
                $stack = [[$j, $i]];
                $seen[$j][$i] = true;
                $cells = [];
                while ($stack) {
                    [$cj, $ci] = array_pop($stack);
                    $cells[] = [$cj, $ci];
                    foreach ([[1, 0], [-1, 0], [0, 1], [0, -1]] as [$dj, $di]) {
                        $nj = $cj + $dj;
                        $ni = $ci + $di;
                        if ($nj >= 0 && $nj < $ny && $ni >= 0 && $ni < $nx && $in[$nj][$ni] && !isset($seen[$nj][$ni])) {
                            $seen[$nj][$ni] = true;
                            $stack[] = [$nj, $ni];
                        }
                    }
                }
                $this->addPiece($cells, $xs, $ys);
            }
        }
    }

    /**
     * @param list<array{0: int, 1: int}> $cells
     * @param list<float> $xs
     * @param list<float> $ys
     */
    private function addPiece(array $cells, array $xs, array $ys): void
    {
        $mine = [];
        $area = 0.0;
        $x0 = $y0 = INF;
        $x1 = $y1 = -INF;
        foreach ($cells as [$j, $i]) {
            $mine[$j][$i] = true;
            $area += ($xs[$i + 1] - $xs[$i]) * ($ys[$j + 1] - $ys[$j]);
            $x0 = min($x0, $xs[$i]);
            $x1 = max($x1, $xs[$i + 1]);
            $y0 = min($y0, $ys[$j]);
            $y1 = max($y1, $ys[$j + 1]);
        }
        // Thinnest cut: the shortest maximal run of cells across any row or column,
        // counting only runs shorter than the tile (a 100 mm plank is not a sliver).
        $thin = INF;
        /**
         * @param array<int, bool> $line
         * @param list<float> $edges
         */
        $runs = function (array $line, array $edges, float $full) use (&$thin): void {
            $take = function (float $len) use (&$thin, $full): void {
                if ($len < $full - 1e-6) {
                    $thin = min($thin, $len);
                }
            };
            ksort($line);
            $start = null;
            $prev = -2;
            foreach (array_keys($line) as $k) {
                if ($start === null || $k !== $prev + 1) {
                    if ($start !== null) {
                        $take($edges[$prev + 1] - $edges[$start]);
                    }
                    $start = $k;
                }
                $prev = $k;
            }
            if ($start !== null) {
                $take($edges[$prev + 1] - $edges[$start]);
            }
        };
        $cols = [];
        foreach ($mine as $j => $row) {
            $runs($row, $xs, $this->grid->tw);
            foreach (array_keys($row) as $i) {
                $cols[$i][$j] = true;
            }
        }
        foreach ($cols as $col) {
            $runs($col, $ys, $this->grid->th);
        }
        $notched = abs($area - ($x1 - $x0) * ($y1 - $y0)) > 1e-6;
        $this->thinnest = min($this->thinnest, $thin);
        $this->pieces[] = ['x0' => $x0, 'y0' => $y0, 'x1' => $x1, 'y1' => $y1, 'w' => $x1 - $x0, 'h' => $y1 - $y0,
            'thin' => $thin, 'area' => $area, 'notched' => $notched, 'full' => false];
    }

    public function toBuy(): int
    {
        return (int) ceil($this->tiles * (1 + $this->room->waste / 100) - 1e-9);
    }

    public function under(float $limit): int
    {
        $n = 0;
        foreach ($this->pieces as $p) {
            if (!$p['full'] && $p['thin'] < $limit - 1e-6) {
                ++$n;
            }
        }
        return $n;
    }

    /**
     * Cut list grouped by size: "w x h" => count (notched pieces keyed by their outer size).
     * @return array<string, int>
     */
    public function cutList(): array
    {
        $list = [];
        foreach ($this->pieces as $p) {
            if ($p['full']) {
                continue;
            }
            $key = sprintf('%d x %d%s', (int) round($p['w']), (int) round($p['h']), $p['notched'] ? ' notched' : '');
            $list[$key] = ($list[$key] ?? 0) + 1;
        }
        uksort($list, fn ($a, $b) => (int) $b <=> (int) $a ?: strnatcmp($b, $a));
        return $list;
    }
}
