<?php

declare(strict_types=1);

namespace Cutward;

/** One way of laying the tile: its size along x and y, the joint, the bond. */
final class Grid
{
    public float $px;
    public float $py;

    public function __construct(public float $tw, public float $th, public float $grout, public int $k, public bool $rotated)
    {
        $this->px = $tw + $grout;
        $this->py = $th + $grout;
    }

    public static function of(Room $room, bool $rotated): self
    {
        return $rotated
            ? new self($room->tileH, $room->tileW, $room->grout, Room::BONDS[$room->bond], true)
            : new self($room->tileW, $room->tileH, $room->grout, Room::BONDS[$room->bond], false);
    }

    /** Sideways shift of row $r in a running bond. */
    public function shift(int $r): float
    {
        return (($r % $this->k + $this->k) % $this->k) / $this->k * $this->px;
    }
}

/**
 * Finds where to start the tile grid so the narrowest cut piece is as wide as possible.
 *
 * The grid is fixed by an offset (ox, oy) inside one period of the tile lattice. Each
 * wall leaves a cut whose width is a sawtooth in the offset, so the smallest cut is the
 * lower envelope of sawtooths. For vertical walls in a running bond, which rows a wall
 * meets depends on oy, so oy is split into cells where that set is fixed; inside a cell
 * the x and y problems separate, and each is the maximum of a lower envelope of lines
 * of slope -1, 0 and +1 on a circle, which lies at a breakpoint or where a rising and a
 * falling line cross. Checking that short list is exact.
 */
final class Optimizer
{
    public const NONE = INF;
    private const EPS = 1e-7;

    /** @var array{v: list<array{at: float, lo: float, hi: float, side: string}>, h: list<array{at: float, lo: float, hi: float, side: string}>} */
    private array $walls;

    public function __construct(private Room $room)
    {
        $this->walls = $room->walls();
    }

    public static function mod(float $a, float $p): float
    {
        $m = fmod($a, $p);
        if ($m < 0) {
            $m += $p;
        }
        return ($m >= $p - self::EPS) ? 0.0 : $m;
    }

    /**
     * Width of the piece a wall leaves, given u = (wall - nearest tile start) mod period.
     * $far: the floor lies on the + side of the wall. NONE when no tile is cut.
     */
    public static function cut(float $u, float $t, bool $far): float
    {
        if ($u < self::EPS) {
            return self::NONE;
        }
        if ($far) {
            return $u < $t - self::EPS ? $t - $u : self::NONE;
        }
        return $u < $t - self::EPS ? $u : self::NONE;
    }

    /**
     * Residues (row mod K) of the rows a vertical wall meets, for a given oy.
     * @param array{at: float, lo: float, hi: float, side: string} $w
     * @return list<int>
     */
    private function rowsMet(Grid $g, array $w, float $oy): array
    {
        $out = [];
        $r0 = (int) floor(($w['lo'] - $g->th - $oy) / $g->py);
        $r1 = (int) ceil(($w['hi'] - $oy) / $g->py);
        for ($r = $r0; $r <= $r1 && count($out) < $g->k; ++$r) {
            $y0 = $oy + $r * $g->py;
            if ($y0 < $w['hi'] - self::EPS && $y0 + $g->th > $w['lo'] + self::EPS) {
                $out[($r % $g->k + $g->k) % $g->k] = true;
            }
        }
        return array_keys($out);
    }

    /** Smallest cut for one grid offset, straight from the definition. */
    public function score(Grid $g, float $ox, float $oy): float
    {
        $best = self::NONE;
        foreach ($this->walls['v'] as $w) {
            foreach ($this->rowsMet($g, $w, $oy) as $res) {
                $u = self::mod($w['at'] - $ox - $g->shift($res), $g->px);
                $best = min($best, self::cut($u, $g->tw, $w['side'] === 'R'));
            }
        }
        foreach ($this->walls['h'] as $w) {
            $v = self::mod($w['at'] - $oy, $g->py);
            $best = min($best, self::cut($v, $g->th, $w['side'] === 'A'));
        }
        return $best;
    }

    /**
     * Lower envelope of sawtooths on a circle: every point where its maximum can sit.
     * @param list<array{0: float, 1: bool}> $funcs [a, far]
     * @param list<float>|null $only
     * @return list<array{0: float, 1: float}> [t, value]
     */
    private static function envelope(array $funcs, float $p, float $t, ?array $only): array
    {
        $cands = [];
        if ($only !== null) {
            $cands = $only;
        } else {
            $cands[] = 0.0;
            foreach ($funcs as [$a, $far]) {
                $cands[] = $a;
                $cands[] = $a - $t;
            }
            foreach ($funcs as [$ai, $fi]) {
                if (!$fi) {
                    continue;
                }
                foreach ($funcs as [$aj, $fj]) {
                    if (!$fj) {
                        $base = ($ai + $aj - $t) / 2;
                        $cands[] = $base;
                        $cands[] = $base + $p / 2;
                    }
                }
            }
        }
        $out = [];
        foreach ($cands as $c) {
            $x = self::mod($c, $p);
            $key = sprintf('%.6f', $x);
            if (isset($out[$key])) {
                continue;
            }
            $val = self::NONE;
            foreach ($funcs as [$a, $far]) {
                $val = min($val, self::cut(self::mod($a - $x, $p), $t, $far));
            }
            $out[$key] = [$x, $val];
        }
        $list = array_values($out);
        usort($list, fn ($m, $n) => [$n[1], $m[0]] <=> [$m[1], $n[0]]);
        return $list;
    }

    /**
     * Horizontal walls cut every row the same way, whatever the bond.
     * @return list<array{0: float, 1: bool}>
     */
    private function hFuncs(Grid $g): array
    {
        $f = [];
        foreach ($this->walls['h'] as $w) {
            $a = self::mod($w['at'], $g->py);
            $f[sprintf('%.6f%s', $a, $w['side'])] = [$a, $w['side'] === 'A'];
        }
        return array_values($f);
    }

    /**
     * Best offsets for one orientation.
     * @return list<array{ox: float, oy: float, score: float}> best first
     */
    public function candidates(Grid $g, float $slack, int $keep = 12): array
    {
        $pinX = $pinY = null;
        foreach ($this->room->pins as $kind => $at) {
            match ($kind) {
                'grout-x' => $pinX = $at + $g->grout / 2,
                'centre-x' => $pinX = $at - $g->tw / 2,
                'grout-y' => $pinY = $at + $g->grout / 2,
                'centre-y' => $pinY = $at - $g->th / 2,
                default => throw new RoomError('unknown pin'),
            };
        }
        $breaks = [0.0];
        foreach ($this->walls['v'] as $w) {
            $breaks[] = self::mod($w['hi'], $g->py);
            $breaks[] = self::mod($w['lo'] - $g->th, $g->py);
        }
        sort($breaks);
        $pts = [];
        foreach ($breaks as $b) {
            if (!$pts || $b - end($pts) > 1e-6) {
                $pts[] = $b;
            }
        }
        $cells = [];
        foreach ($pts as $i => $b) {
            $cells[] = [$b, $b];
            $cells[] = [$b, $pts[$i + 1] ?? $g->py];
        }
        $hAll = $this->hFuncs($g);
        $hEnv = self::envelope($hAll, $g->py, $g->th, $pinY === null ? null : [$pinY]);
        $found = [];
        foreach ($cells as [$lo, $hi]) {
            $point = $hi - $lo < 1e-9;
            if (!$point && $hi - $lo < 4e-6) {
                continue;
            }
            $mid = $point ? $lo : ($lo + $hi) / 2;
            // The y side: global envelope points inside this cell, plus the cell's own edges.
            $ys = [];
            if ($pinY !== null) {
                $py = self::mod($pinY, $g->py);
                if (($point && abs($py - $lo) < 1e-6) || (!$point && $py > $lo + 1e-6 && $py < $hi - 1e-6)) {
                    $ys[] = $hEnv[0];
                }
            } elseif ($point) {
                $ys = self::envelope($hAll, $g->py, $g->th, [$lo]);
            } else {
                foreach ($hEnv as $c) {
                    if ($c[0] > $lo + 2e-6 && $c[0] < $hi - 2e-6) {
                        $ys[] = $c;
                    }
                }
                foreach (self::envelope($hAll, $g->py, $g->th, [$lo + 2e-6, $hi - 2e-6]) as $c) {
                    $ys[] = $c;
                }
                usort($ys, fn ($m, $n) => $n[1] <=> $m[1]);
            }
            if (!$ys) {
                continue;
            }
            $vf = [];
            foreach ($this->walls['v'] as $w) {
                foreach ($this->rowsMet($g, $w, $mid) as $res) {
                    $a = self::mod($w['at'] - $g->shift($res), $g->px);
                    $vf[sprintf('%.6f%s', $a, $w['side'])] = [$a, $w['side'] === 'R'];
                }
            }
            $xs = self::envelope(array_values($vf), $g->px, $g->tw, $pinX === null ? null : [$pinX]);
            foreach (array_slice($xs, 0, 4) as [$ox, $gx]) {
                if ($gx < $xs[0][1] - $slack) {
                    break;
                }
                foreach (array_slice($ys, 0, 4) as [$oy, $hy]) {
                    if ($hy < $ys[0][1] - $slack) {
                        break;
                    }
                    $found[] = ['ox' => $ox, 'oy' => $oy, 'score' => min($gx, $hy)];
                }
            }
        }
        usort($found, fn ($m, $n) => [$n['score'], $m['oy'], $m['ox']] <=> [$m['score'], $n['oy'], $n['ox']]);
        if (!$found) {
            return [];
        }
        $top = $found[0]['score'];
        $out = [];
        foreach ($found as $f) {
            if ($f['score'] < $top - $slack || count($out) >= $keep) {
                break;
            }
            $out[] = $f;
        }
        return $out;
    }

    /** Grid search, for tests: the best smallest cut on an evenly spaced set of offsets. */
    public function bruteForce(Grid $g, int $steps): float
    {
        $best = -1.0;
        for ($i = 0; $i < $steps; ++$i) {
            for ($j = 0; $j < $steps; ++$j) {
                $best = max($best, $this->score($g, $i * $g->px / $steps, $j * $g->py / $steps));
            }
        }
        return $best;
    }
}
