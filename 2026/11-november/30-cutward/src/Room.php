<?php

declare(strict_types=1);

namespace Cutward;

final class RoomError extends \RuntimeException
{
}

/**
 * A floor to tile: a rectilinear room outline (millimetres), rectangular things
 * that stay untiled (a vanity, a bath), the tile, the joint and the bond.
 */
final class Room
{
    public const MAX_BYTES = 65536;
    public const MAX_LINES = 400;
    public const MAX_VERTICES = 64;
    public const MAX_OBSTACLES = 16;
    public const MAX_COORD = 50000.0;
    public const MAX_TILES = 5000;
    public const BONDS = ['stack' => 1, 'half' => 2, 'third' => 3];

    public string $name = 'Floor';
    public float $tileW = 0.0;
    public float $tileH = 0.0;
    public float $grout = 3.0;
    public string $bond = 'stack';
    public string $orientation = 'any';
    public float $minCut = 50.0;
    public float $slack = 5.0;
    public float $waste = 10.0;
    /** @var list<array{0: float, 1: float}> counter-clockwise outline */
    public array $outline = [];
    /** @var list<array{name: string, x0: float, y0: float, x1: float, y1: float}> */
    public array $obstacles = [];
    /** @var array<string, float> pin kind => coordinate */
    public array $pins = [];

    public static function parse(string $text): self
    {
        if (strlen($text) > self::MAX_BYTES) {
            throw new RoomError('room file is larger than 64 KB');
        }
        if (!mb_check_encoding($text, 'UTF-8') || preg_match('/[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]/', $text)) {
            throw new RoomError('room file must be plain UTF-8 text');
        }
        $lines = preg_split('/\r\n|\n|\r/', $text) ?: [];
        if (count($lines) > self::MAX_LINES) {
            throw new RoomError('room file has more than ' . self::MAX_LINES . ' lines');
        }
        $room = new self();
        $seen = [];
        foreach ($lines as $i => $raw) {
            $line = trim((string) preg_replace('/#.*$/', '', $raw));
            if ($line === '') {
                continue;
            }
            $at = 'line ' . ($i + 1);
            $parts = preg_split('/\s+/', $line, 2) ?: [];
            $key = strtolower($parts[0]);
            $rest = trim($parts[1] ?? '');
            if ($key !== 'obstacle' && $key !== 'pin' && isset($seen[$key])) {
                throw new RoomError("$at: '$key' given twice");
            }
            $seen[$key] = true;
            switch ($key) {
                case 'name':
                    if (!preg_match('/^[\p{L}\p{N} ._\'-]{1,40}$/u', $rest)) {
                        throw new RoomError("$at: name must be 1-40 letters, digits, spaces or . _ ' -");
                    }
                    $room->name = $rest;
                    break;
                case 'tile':
                    $n = self::numbers($rest, 2, $at);
                    $room->tileW = self::bounded($n[0], 20, 2000, "$at: tile width");
                    $room->tileH = self::bounded($n[1], 20, 2000, "$at: tile height");
                    break;
                case 'grout':
                    $room->grout = self::bounded(self::numbers($rest, 1, $at)[0], 0, 20, "$at: grout");
                    break;
                case 'bond':
                    if (!isset(self::BONDS[$rest])) {
                        throw new RoomError("$at: bond must be stack, half or third");
                    }
                    $room->bond = $rest;
                    break;
                case 'orientation':
                    if (!in_array($rest, ['any', 'as-given', 'rotated'], true)) {
                        throw new RoomError("$at: orientation must be any, as-given or rotated");
                    }
                    $room->orientation = $rest;
                    break;
                case 'min-cut':
                    $room->minCut = self::bounded(self::numbers($rest, 1, $at)[0], 0, 1000, "$at: min-cut");
                    break;
                case 'slack':
                    $room->slack = self::bounded(self::numbers($rest, 1, $at)[0], 0, 100, "$at: slack");
                    break;
                case 'waste':
                    $room->waste = self::bounded(self::numbers($rest, 1, $at)[0], 0, 50, "$at: waste");
                    break;
                case 'room':
                    $room->outline = self::outlineOf($rest, $at);
                    break;
                case 'obstacle':
                    if (count($room->obstacles) >= self::MAX_OBSTACLES) {
                        throw new RoomError("$at: at most " . self::MAX_OBSTACLES . ' obstacles');
                    }
                    if (!preg_match('/^([A-Za-z][A-Za-z0-9_-]{0,23})\s+(.+)$/', $rest, $m)) {
                        throw new RoomError("$at: obstacle needs a name (letters, digits, _ -) then x0 y0 x1 y1");
                    }
                    $n = self::numbers($m[2], 4, $at);
                    foreach ($n as $v) {
                        self::bounded($v, -self::MAX_COORD, self::MAX_COORD, "$at: obstacle corner");
                    }
                    $room->obstacles[] = ['name' => $m[1], 'x0' => min($n[0], $n[2]), 'y0' => min($n[1], $n[3]),
                        'x1' => max($n[0], $n[2]), 'y1' => max($n[1], $n[3])];
                    break;
                case 'pin':
                    if (!preg_match('/^(grout-x|grout-y|centre-x|centre-y)\s+(\S+)$/', $rest, $m)) {
                        throw new RoomError("$at: pin must be grout-x, grout-y, centre-x or centre-y then a coordinate");
                    }
                    $axis = substr($m[1], -1);
                    foreach (array_keys($room->pins) as $k) {
                        if (substr($k, -1) === $axis) {
                            throw new RoomError("$at: only one pin per axis");
                        }
                    }
                    $room->pins[$m[1]] = self::bounded(self::numbers($m[2], 1, $at)[0], -self::MAX_COORD, self::MAX_COORD, "$at: pin");
                    break;
                default:
                    throw new RoomError("$at: unknown setting '" . mb_substr($key, 0, 20) . "'");
            }
        }
        $room->validate();
        return $room;
    }

    /** @return list<float> */
    private static function numbers(string $s, int $count, string $at): array
    {
        $tokens = preg_split('/[\s,]+/', trim($s)) ?: [];
        if (count($tokens) !== $count) {
            throw new RoomError("$at: expected $count number(s)");
        }
        $out = [];
        foreach ($tokens as $t) {
            if (!preg_match('/^-?\d{1,6}(\.\d{1,3})?$/', $t)) {
                throw new RoomError("$at: '" . mb_substr($t, 0, 16) . "' is not a plain number of millimetres");
            }
            $out[] = (float) $t;
        }
        return $out;
    }

    private static function bounded(float $v, float $lo, float $hi, string $what): float
    {
        if ($v < $lo || $v > $hi) {
            throw new RoomError("$what must be between $lo and $hi");
        }
        return $v;
    }

    /** @return list<array{0: float, 1: float}> */
    private static function outlineOf(string $s, string $at): array
    {
        $pairs = array_map('trim', explode(',', $s));
        if (count($pairs) < 4 || count($pairs) > self::MAX_VERTICES) {
            throw new RoomError("$at: room needs 4 to " . self::MAX_VERTICES . ' corners, separated by commas');
        }
        $pts = [];
        foreach ($pairs as $p) {
            $n = self::numbers($p, 2, $at);
            $pts[] = [self::bounded($n[0], -self::MAX_COORD, self::MAX_COORD, "$at: x"),
                self::bounded($n[1], -self::MAX_COORD, self::MAX_COORD, "$at: y")];
        }
        return $pts;
    }

    private function validate(): void
    {
        if ($this->tileW <= 0) {
            throw new RoomError("missing 'tile WIDTH HEIGHT'");
        }
        if (!$this->outline) {
            throw new RoomError("missing 'room x y, x y, ...'");
        }
        $n = count($this->outline);
        for ($i = 0; $i < $n; ++$i) {
            [$ax, $ay] = $this->outline[$i];
            [$bx, $by] = $this->outline[($i + 1) % $n];
            if (($ax === $bx) === ($ay === $by)) {
                throw new RoomError('every wall must run straight along x or y and have length (corner ' . ($i + 1) . ')');
            }
        }
        for ($i = 0; $i < $n; ++$i) {
            for ($j = $i + 2; $j < $n; ++$j) {
                if ($i === 0 && $j === $n - 1) {
                    continue;
                }
                if (self::segmentsTouch($this->outline[$i], $this->outline[($i + 1) % $n], $this->outline[$j], $this->outline[($j + 1) % $n])) {
                    throw new RoomError('the room outline crosses itself (walls ' . ($i + 1) . ' and ' . ($j + 1) . ')');
                }
            }
        }
        $area = $this->signedArea();
        if ($area < 0) {
            $this->outline = array_reverse($this->outline);
        }
        foreach ($this->obstacles as $k => $o) {
            if ($o['x1'] - $o['x0'] < 1 || $o['y1'] - $o['y0'] < 1) {
                throw new RoomError("obstacle {$o['name']} has no area");
            }
            foreach ([[$o['x0'], $o['y0']], [$o['x1'], $o['y0']], [$o['x1'], $o['y1']], [$o['x0'], $o['y1']]] as $c) {
                if (!$this->insideOutline($c[0], $c[1], true)) {
                    throw new RoomError("obstacle {$o['name']} is not inside the room");
                }
            }
            for ($i = 0; $i < $n; ++$i) {
                [$ax, $ay] = $this->outline[$i];
                [$bx, $by] = $this->outline[($i + 1) % $n];
                if (max($ax, $bx) > $o['x0'] && min($ax, $bx) < $o['x1'] && max($ay, $by) > $o['y0'] && min($ay, $by) < $o['y1']) {
                    throw new RoomError("obstacle {$o['name']} crosses a wall");
                }
            }
            foreach (array_slice($this->obstacles, 0, $k) as $p) {
                if ($p['x0'] < $o['x1'] && $o['x0'] < $p['x1'] && $p['y0'] < $o['y1'] && $o['y0'] < $p['y1']) {
                    throw new RoomError("obstacles {$p['name']} and {$o['name']} overlap");
                }
            }
        }
        $tileArea = ($this->tileW + $this->grout) * ($this->tileH + $this->grout);
        if (abs($area) / $tileArea > self::MAX_TILES) {
            throw new RoomError('the floor needs more than ' . self::MAX_TILES . ' tiles; split it into rooms');
        }
    }

    /**
     * @param array{0: float, 1: float} $a
     * @param array{0: float, 1: float} $b
     * @param array{0: float, 1: float} $c
     * @param array{0: float, 1: float} $d
     */
    private static function segmentsTouch(array $a, array $b, array $c, array $d): bool
    {
        return max(min($a[0], $b[0]), min($c[0], $d[0])) <= min(max($a[0], $b[0]), max($c[0], $d[0]))
            && max(min($a[1], $b[1]), min($c[1], $d[1])) <= min(max($a[1], $b[1]), max($c[1], $d[1]));
    }

    public function signedArea(): float
    {
        $s = 0.0;
        $n = count($this->outline);
        for ($i = 0; $i < $n; ++$i) {
            [$ax, $ay] = $this->outline[$i];
            [$bx, $by] = $this->outline[($i + 1) % $n];
            $s += $ax * $by - $bx * $ay;
        }
        return $s / 2;
    }

    /** Ray casting; points on the outline count as inside when $edges is true. */
    public function insideOutline(float $x, float $y, bool $edges = false): bool
    {
        $n = count($this->outline);
        $in = false;
        for ($i = 0, $j = $n - 1; $i < $n; $j = $i++) {
            [$xi, $yi] = $this->outline[$i];
            [$xj, $yj] = $this->outline[$j];
            if ($edges && min($xi, $xj) <= $x && $x <= max($xi, $xj) && min($yi, $yj) <= $y && $y <= max($yi, $yj)) {
                return true;
            }
            if (($yi > $y) !== ($yj > $y) && $x < ($xj - $xi) * ($y - $yi) / ($yj - $yi) + $xi) {
                $in = !$in;
            }
        }
        return $in;
    }

    public function isFloor(float $x, float $y): bool
    {
        if (!$this->insideOutline($x, $y)) {
            return false;
        }
        foreach ($this->obstacles as $o) {
            if ($x > $o['x0'] && $x < $o['x1'] && $y > $o['y0'] && $y < $o['y1']) {
                return false;
            }
        }
        return true;
    }

    /**
     * Every wall with the side the floor is on. Vertical walls: side 'L' means the
     * floor is at smaller x, 'R' at larger x. Horizontal: 'B' floor below, 'A' above.
     * @return array{v: list<array{at: float, lo: float, hi: float, side: string}>, h: list<array{at: float, lo: float, hi: float, side: string}>}
     */
    public function walls(): array
    {
        $v = [];
        $h = [];
        $add = function (array $a, array $b) use (&$v, &$h): void {
            // Counter-clockwise: the floor is on the left of the direction of travel.
            if ($a[0] === $b[0]) {
                $v[] = ['at' => $a[0], 'lo' => min($a[1], $b[1]), 'hi' => max($a[1], $b[1]), 'side' => $b[1] > $a[1] ? 'L' : 'R'];
            } else {
                $h[] = ['at' => $a[1], 'lo' => min($a[0], $b[0]), 'hi' => max($a[0], $b[0]), 'side' => $b[0] > $a[0] ? 'A' : 'B'];
            }
        };
        $n = count($this->outline);
        for ($i = 0; $i < $n; ++$i) {
            $add($this->outline[$i], $this->outline[($i + 1) % $n]);
        }
        foreach ($this->obstacles as $o) {
            // Holes run clockwise so the floor stays on the left.
            $c = [[$o['x0'], $o['y0']], [$o['x0'], $o['y1']], [$o['x1'], $o['y1']], [$o['x1'], $o['y0']]];
            for ($i = 0; $i < 4; ++$i) {
                $add($c[$i], $c[($i + 1) % 4]);
            }
        }
        return ['v' => $v, 'h' => $h];
    }

    /** @return array{0: float, 1: float, 2: float, 3: float} */
    public function bounds(): array
    {
        $xs = array_column($this->outline, 0);
        $ys = array_column($this->outline, 1);
        return [min($xs), min($ys), max($xs), max($ys)];
    }
}
