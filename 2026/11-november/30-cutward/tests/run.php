<?php

declare(strict_types=1);

// Tests for Cutward: php tests/run.php
foreach (['Room', 'Optimizer', 'Layout', 'Planner', 'Report', 'Cli'] as $file) {
    require_once __DIR__ . "/../src/$file.php";
}

use Cutward\Cli;
use Cutward\Grid;
use Cutward\Layout;
use Cutward\Optimizer;
use Cutward\Planner;
use Cutward\Report;
use Cutward\Room;
use Cutward\RoomError;

$checks = 0;
$failed = 0;
function check(bool $ok, string $what): void
{
    global $checks, $failed;
    ++$checks;
    if (!$ok) {
        ++$failed;
        echo "  FAIL: $what\n";
    }
}
function error_of(string $text): string
{
    try {
        Room::parse($text);
        return '';
    } catch (RoomError $e) {
        return $e->getMessage();
    }
}
/**
 * @param list<string> $args
 * @return array{0: int, 1: string, 2: string}
 */
function cli(array $args, string $stdin = ''): array
{
    $in = fopen('php://memory', 'r+') ?: throw new RuntimeException('no memory stream');
    fwrite($in, $stdin);
    rewind($in);
    $out = fopen('php://memory', 'r+') ?: throw new RuntimeException('no memory stream');
    $err = fopen('php://memory', 'r+') ?: throw new RuntimeException('no memory stream');
    $code = Cli::run($args, $in, $out, $err);
    rewind($out);
    rewind($err);
    return [$code, (string) stream_get_contents($out), (string) stream_get_contents($err)];
}
function rect(float $w, float $h, string $extra = ''): string
{
    return "tile 300 300\ngrout 0\nroom 0 0, $w 0, $w $h, 0 $h\n$extra";
}

echo "Sawtooth cuts\n";
check(Optimizer::cut(0.0, 300, true) === INF, 'wall on a tile edge cuts nothing (floor beyond)');
check(Optimizer::cut(0.0, 300, false) === INF, 'wall on a tile edge cuts nothing (floor before)');
check(Optimizer::cut(100, 300, true) == 200.0, 'floor beyond the wall keeps the far part');
check(Optimizer::cut(100, 300, false) == 100.0, 'floor before the wall keeps the near part');
check(Optimizer::cut(301, 300, true) === INF && Optimizer::cut(301, 300, false) === INF, 'wall in a grout joint cuts nothing');
check(Optimizer::mod(-1, 300) == 299.0 && Optimizer::mod(600, 300) == 0.0, 'positive modulo');

echo "A worked example\n";
// 1000 mm across 300 mm tiles: 100 mm left over. Best is 2 full tiles and 200 mm each side.
$room = Room::parse(rect(1000, 1000));
$opt = new Optimizer($room);
$g = Grid::of($room, false);
$c = $opt->candidates($g, 0.0);
check(abs($c[0]['score'] - 200) < 1e-6, 'balanced 200 mm cuts in a 1000 mm square (got ' . $c[0]['score'] . ')');
check(abs($opt->score($g, $c[0]['ox'], $c[0]['oy']) - $c[0]['score']) < 1e-6, 'reported score matches the definition');
check(abs($opt->score($g, 0, 0) - 100) < 1e-6, 'starting in the corner leaves a 100 mm strip');
$l = new Layout($room, $g, $c[0]['ox'], $c[0]['oy']);
check($l->tiles === 16 && $l->full === 4 && abs($l->thinnest - 200) < 1e-6, "layout: 16 tiles, 4 full, thinnest 200 (got {$l->tiles}, {$l->full}, {$l->thinnest})");
$exact = Room::parse(rect(900, 600));
$l = new Layout($exact, Grid::of($exact, false), 0, 0);
check($l->cut === 0 && $l->tiles === 6 && is_infinite($l->thinnest), 'a room that is a whole number of tiles needs no cuts');

echo "Exact optimiser against brute force\n";
mt_srand(20261130);
$worst = 0.0;
for ($trial = 0; $trial < 40; ++$trial) {
    $w = mt_rand(1200, 4000);
    $h = mt_rand(1200, 4000);
    $nx = mt_rand(300, $w - 300);
    $ny = mt_rand(300, $h - 300);
    $tw = mt_rand(10, 60) * 10;
    $th = mt_rand(10, 60) * 10;
    $bond = ['stack', 'half', 'third'][$trial % 3];
    $obs = $trial % 2 ? sprintf("obstacle Box %d %d %d %d\n", 100, 100, 100 + mt_rand(50, 250), 100 + mt_rand(50, 250)) : '';
    $text = "tile $tw $th\ngrout " . mt_rand(0, 5) . "\nbond $bond\nroom 0 0, $w 0, $w $ny, $nx $ny, $nx $h, 0 $h\n$obs";
    $room = Room::parse($text);
    $opt = new Optimizer($room);
    foreach ([false, true] as $rot) {
        $g = Grid::of($room, $rot);
        $c = $opt->candidates($g, 0.0);
        $best = $c[0]['score'];
        $brute = $opt->bruteForce($g, 60);
        $direct = $opt->score($g, $c[0]['ox'], $c[0]['oy']);
        check($best >= $brute - 1e-6, "trial $trial rot $rot: exact $best >= grid search $brute");
        check(abs($direct - $best) < 1e-3 || (is_infinite($direct) && is_infinite($best)), "trial $trial: score at the pick ($direct) equals the claim ($best)");
        if (!is_infinite($best) && !is_infinite($brute)) {
            $worst = max($worst, $best - $brute);
        }
    }
}
echo '  (largest gain of exact over a 60x60 grid search: ' . round($worst, 2) . " mm)\n";

echo "Layout bookkeeping\n";
mt_srand(7);
for ($trial = 0; $trial < 15; ++$trial) {
    $w = mt_rand(1000, 3000);
    $h = mt_rand(1000, 3000);
    $text = 'tile ' . mt_rand(100, 600) . ' ' . mt_rand(100, 600) . "\ngrout 0\nbond " . ['stack', 'half', 'third'][$trial % 3]
        . "\nroom 0 0, $w 0, $w $h, 0 $h\nobstacle Bath 0 0 700 500\nobstacle Post 900 900 1000 1000\n";
    $room = Room::parse($text);
    $g = Grid::of($room, false);
    $l = new Layout($room, $g, mt_rand(0, 1000) / 7, mt_rand(0, 1000) / 7);
    $area = array_sum(array_column($l->pieces, 'area'));
    $floor = $w * $h - 700 * 500 - 100 * 100;
    check(abs($area - $floor) < 1e-3, "trial $trial: pieces cover the floor exactly ($area vs $floor)");
    $thin = INF;
    foreach ($l->pieces as $p) {
        if (!$p['full']) {
            $thin = min($thin, $p['thin']);
        }
    }
    check($thin === $l->thinnest, "trial $trial: thinnest is the thinnest cut piece");
}
// A tile around a small post is one tile with a hole: notched, not two tiles.
$room = Room::parse("tile 600 600\ngrout 0\nroom 0 0, 1200 0, 1200 1200, 0 1200\nobstacle Post 250 250 350 350\n");
$l = new Layout($room, Grid::of($room, false), 0, 0);
check($l->tiles === 4 && $l->cut === 1, 'post inside one tile: four tiles, one cut');
check(count(array_filter($l->pieces, fn ($p) => $p['notched'])) === 1, 'the tile around the post is notched');
check(abs($l->thinnest - 250) < 1e-6, 'thinnest part of a tile around a post is the narrow side (250 mm)');
// A strip narrower than a tile, cut on both sides: the per-wall model can't see it, the layout can.
$room = Room::parse("tile 600 600\ngrout 0\nroom 0 0, 1000 0, 1000 1000, 0 1000\nobstacle Bench 0 400 1000 990\n");
check(true, 'a full-width bench is allowed');
$plan = Planner::plan($room);
check($plan['best']->thinnest <= 10 + 1e-6, 'a 10 mm strip behind a bench is reported as 10 mm');

echo "Planner\n";
$plan = Planner::plan(Room::parse((string) file_get_contents(__DIR__ . '/../examples/ensuite.txt')));
check($plan['best']->thinnest > $plan['naive']->thinnest, 'ensuite: better than starting in the corner');
check($plan['best']->under(75) === 0, 'ensuite: no piece under 75 mm');
$plan = Planner::plan(Room::parse(rect(1000, 1000, "pin centre-x 500\npin grout-y 0\n")));
$centred = false;
foreach ($plan['best']->pieces as $p) {
    $centred = $centred || (abs(($p['x0'] + $p['x1']) / 2 - 500) < 1e-6 && $p['full']);
}
check($centred, 'pin centre-x puts a tile centre on the line');
check(abs(Optimizer::mod($plan['best']->oy, 300)) < 1e-6, 'pin grout-y puts a joint on the line');
$planks = "tile 600 100\ngrout 0\nroom 0 0, 3000 0, 3000 650, 0 650\n";
$plan = Planner::plan(Room::parse($planks . "min-cut 80\n"));
check($plan['best']->grid->rotated && abs($plan['best']->thinnest - 325) < 1e-6, 'min-cut 80: a 650 mm deep room turns 600 x 100 planks to avoid 75 mm strips');
$plan = Planner::plan(Room::parse($planks . "min-cut 50\n"));
check(!$plan['best']->grid->rotated && $plan['best']->tiles === 35, 'min-cut 50: 75 mm strips are fine, so keep the planks that need fewer tiles');
check(abs($plan['best']->thinnest - 75) < 1e-6, 'five full rows and two 75 mm strips');
$plan = Planner::plan(Room::parse($planks . "min-cut 80\norientation as-given\n"));
check(!$plan['best']->grid->rotated && $plan['best']->under(80) > 0, 'orientation as-given is respected even when it leaves strips');

echo "Bad input\n";
check(str_contains(error_of(str_repeat('#', 70000)), '64 KB'), 'file too large');
check(str_contains(error_of("tile 300 300\x00"), 'plain'), 'NUL byte');
check(str_contains(error_of("\xff\xfe"), 'UTF-8'), 'not UTF-8');
check(str_contains(error_of(str_repeat("\n", 500)), 'lines'), 'too many lines');
check(str_contains(error_of(rect(1000, 1000, "tile 300 300\n")), 'twice'), 'setting given twice');
check(str_contains(error_of(rect(1000, 1000, "colour red\n")), 'unknown'), 'unknown setting');
check(str_contains(error_of('tile 1e9 300'), 'plain number'), 'scientific notation');
check(str_contains(error_of('tile NAN INF'), 'plain number'), 'NaN and infinity');
check(str_contains(error_of('tile 5 300'), 'between'), 'tile too small');
check(str_contains(error_of('tile 300 300 300'), 'expected'), 'too many numbers');
check(str_contains(error_of("tile 300 300\ngrout 50"), 'between'), 'grout too wide');
check(str_contains(error_of("tile 300 300\nbond herringbone"), 'bond'), 'unknown bond');
check(str_contains(error_of("tile 300 300\nroom 0 0, 99999999 0, 1 1, 0 1"), 'number'), 'coordinate too long');
check(str_contains(error_of("tile 300 300\nroom 0 0, 60000 0, 60000 10, 0 10"), 'between'), 'coordinate out of range');
check(str_contains(error_of("tile 300 300\nroom 0 0, 1000 0, 1000 1000"), 'corners'), 'too few corners');
$many = implode(', ', array_map(fn ($i) => ($i % 2 ? "$i 0" : "$i 1"), range(0, 70)));
check(str_contains(error_of("tile 300 300\nroom $many"), 'corners'), 'too many corners');
check(str_contains(error_of("tile 300 300\nroom 0 0, 1000 0, 500 1000, 0 1000"), 'straight'), 'slanted wall');
check(str_contains(error_of("tile 300 300\nroom 0 0, 1000 0, 1000 0, 0 1000"), 'straight'), 'zero-length wall');
check(str_contains(error_of("tile 300 300\nroom 0 0, 1000 0, 1000 1000, 500 1000, 500 -500, 200 -500, 200 1000, 0 1000"), 'crosses'), 'self-crossing outline');
check(str_contains(error_of(rect(1000, 1000, "obstacle Bath 900 900 1200 1200\n")), 'not inside'), 'obstacle outside the room');
check(str_contains(error_of(rect(1000, 1000, "obstacle A 100 100 400 400\nobstacle B 300 300 500 500\n")), 'overlap'), 'overlapping obstacles');
check(str_contains(error_of(rect(1000, 1000, "obstacle A 100 100 100 400\n")), 'no area'), 'flat obstacle');
check(str_contains(error_of(rect(1000, 1000, "obstacle <script> 1 1 2 2\n")), 'needs a name'), 'markup in an obstacle name');
check(str_contains(error_of(rect(1000, 1000, "name <b>hi</b>\n")), 'name must'), 'markup in the room name');
check(str_contains(error_of(rect(1000, 1000, "pin centre-x 10\npin grout-x 20\n")), 'one pin'), 'two pins on one axis');
check(str_contains(error_of("tile 20 20\ngrout 0\nroom 0 0, 50000 0, 50000 50000, 0 50000"), 'tiles'), 'too many tiles');
check(str_contains(error_of("grout 3"), 'tile'), 'missing tile');
check(str_contains(error_of("tile 300 300"), 'room'), 'missing room');
$cw = Room::parse("tile 300 300\nroom 0 0, 0 1000, 1000 1000, 1000 0\n");
check($cw->signedArea() > 0, 'a clockwise outline is turned counter-clockwise');

echo "Command line and files\n";
$tmp = sys_get_temp_dir() . '/cutward-test-' . getmypid();
mkdir($tmp, 0700);
[$code, $out] = cli([__DIR__ . '/../examples/ensuite.txt', '--html', "$tmp/out.html"]);
check($code === 0 && str_contains($out, 'Start the grid here'), 'runs on the ensuite');
$html = (string) file_get_contents("$tmp/out.html");
check(str_contains($html, '<svg') && str_contains($html, 'Content-Security-Policy') && !str_contains($html, '<script'), 'HTML has plans, a CSP and no scripts');
[$code, $out] = cli(['-', '--min-cut', '250'], rect(1000, 1000));
check($code === 3, 'exit 3 when a piece is under min-cut');
[$code] = cli(['-', '--bond', "half\nroom 0 0"], rect(1000, 1000));
check($code === 1, 'an option value cannot smuggle in a line');
[$code] = cli(['-', '--html', "$tmp/out.txt"], rect(1000, 1000));
check($code === 1, '--html must end in .html');
symlink("$tmp/out.html", "$tmp/link.html");
[$code] = cli(['-', '--html', "$tmp/link.html"], rect(1000, 1000));
check($code === 1, '--html refuses to write through a link');
[$code] = cli(['-', '--html', "$tmp/nowhere/x.html"], rect(1000, 1000));
check($code === 1, '--html folder must exist');
[$code] = cli([$tmp]);
check($code === 1, 'a folder is not a room file');
symlink(__DIR__ . '/../examples/ensuite.txt', "$tmp/link.txt");
[$code] = cli(["$tmp/link.txt"]);
check($code === 1, 'a link is not followed');
[$code] = cli([]);
check($code === 2, 'no arguments is a usage error');
[$code] = cli(['a', 'b']);
check($code === 2, 'two files is a usage error');
$name = Room::parse(rect(1000, 1000, "name Kid's room\n"));
check(str_contains(Report::html($name, Planner::plan($name)), 'Kid&#039;s room'), 'names are escaped in HTML');
foreach (glob("$tmp/*") ?: [] as $f) {
    unlink($f);
}
foreach (glob("$tmp/.cutward*") ?: [] as $f) {
    unlink($f);
}
rmdir($tmp);

echo "Speed\n";
$t = microtime(true);
$big = '';
$pts = [];
for ($i = 0; $i < 30; ++$i) {
    $pts[] = sprintf('%d %d', $i * 600, ($i % 2) * 400);
    $pts[] = sprintf('%d %d', ($i + 1) * 600, ($i % 2) * 400);
}
$pts[] = '18000 20000';
$pts[] = '0 20000';
$plan = Planner::plan(Room::parse("tile 300 300\ngrout 3\nbond third\nroom " . implode(', ', $pts) . "\n"));
$secs = microtime(true) - $t;
check($secs < 20, "a 62-corner, 360 m2 floor plans in under 20 s ($secs s)");

echo "\n$checks checks, $failed failed\n";
/** @var int $failed set by check() */
exit($failed > 0 ? 1 : 0);
