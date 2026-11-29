<?php

declare(strict_types=1);

namespace Cutward;

/** Puts it together: exact offsets per orientation, real layouts for the finalists, a choice. */
final class Planner
{
    public const MAX_SECONDS = 20;

    /**
     * @return array{best: Layout, score: float, naive: Layout, naiveScore: float, finalists: int}
     */
    public static function plan(Room $room): array
    {
        $deadline = microtime(true) + self::MAX_SECONDS;
        $opt = new Optimizer($room);
        $square = abs($room->tileW - $room->tileH) < 1e-9;
        $turns = match ($room->orientation) {
            'as-given' => [false],
            'rotated' => [true],
            default => $square ? [false] : [false, true],
        };
        $cands = [];
        foreach ($turns as $rot) {
            $g = Grid::of($room, $rot);
            foreach ($opt->candidates($g, $room->slack) as $c) {
                $cands[] = $c + ['grid' => $g];
            }
        }
        if (!$cands) {
            throw new RoomError('no tile grid satisfies the pins');
        }
        // Finalists: the best few starts of each orientation, laid for real. Then fewest
        // pieces under min-cut, fewest tiles, thickest thinnest cut, in that order.
        $layouts = [];
        foreach ($turns as $rot) {
            $mine = array_values(array_filter($cands, fn ($c) => $c['grid']->rotated === $rot));
            foreach ($mine as $i => $c) {
                if ($i >= 8 || ($layouts && microtime(true) > $deadline)) {
                    break;
                }
                $layouts[] = [new Layout($room, $c['grid'], $c['ox'], $c['oy']), $c['score']];
            }
        }
        $min = $room->minCut;
        usort($layouts, fn ($a, $b) => [$a[0]->under($min), $a[0]->tiles, $b[0]->thinnest] <=> [$b[0]->under($min), $b[0]->tiles, $a[0]->thinnest]);
        [$bx0, $by0] = $room->bounds();
        $g0 = Grid::of($room, $room->orientation === 'rotated');
        $naive = new Layout($room, $g0, $bx0, $by0);
        return [
            'best' => $layouts[0][0],
            'score' => $layouts[0][1],
            'naive' => $naive,
            'naiveScore' => $opt->score($g0, $bx0, $by0),
            'finalists' => count($layouts),
        ];
    }
}
