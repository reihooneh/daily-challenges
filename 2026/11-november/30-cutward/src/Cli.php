<?php

declare(strict_types=1);

namespace Cutward;

/**
 * cutward ROOM.txt [--html OUT.html] [--min-cut MM] [--bond stack|half|third]   (- reads standard input)
 * Exit codes: 0 no piece under min-cut, 3 some piece is under it, 1 bad room, 2 usage.
 */
final class Cli
{
    private const USAGE = "usage: cutward ROOM.txt [--html OUT.html] [--min-cut MM] [--bond stack|half|third]   (- reads standard input)\n";

    /**
     * @param list<string> $args
     * @param resource $in
     * @param resource $out
     * @param resource $err
     */
    public static function run(array $args, mixed $in, mixed $out, mixed $err): int
    {
        $path = null;
        $html = null;
        $over = [];
        for ($i = 0; $i < count($args); ++$i) {
            $a = $args[$i];
            if (in_array($a, ['--html', '--min-cut', '--bond'], true) && isset($args[$i + 1])) {
                $v = $args[++$i];
                if ($a === '--html') {
                    $html = $v;
                } else {
                    $over[substr($a, 2)] = $v;
                }
            } elseif ($path === null && ($a === '-' || !str_starts_with($a, '-'))) {
                $path = $a;
            } else {
                $path = null;
                break;
            }
        }
        if ($path === null) {
            fwrite($err, self::USAGE);
            return 2;
        }
        try {
            $text = self::read($path, $in);
            foreach ($over as $key => $value) {
                if (!preg_match('/^[A-Za-z0-9.]{1,12}$/', $value)) {
                    throw new RoomError("--$key: bad value");
                }
                // Later settings replace earlier ones by removing the old line first.
                $text = (string) preg_replace('/^\s*' . preg_quote($key, '/') . '\b.*$/mi', '', $text);
                $text .= "\n$key $value\n";
            }
            $room = Room::parse($text);
            set_time_limit(Planner::MAX_SECONDS + 10);
            $plan = Planner::plan($room);
            fwrite($out, Report::text($room, $plan));
            if ($html !== null) {
                self::write($html, Report::html($room, $plan));
                fwrite($out, "\nWrote " . basename($html) . "\n");
            }
            return $plan['best']->under($room->minCut) > 0 ? 3 : 0;
        } catch (RoomError $e) {
            fwrite($err, 'cutward: ' . $e->getMessage() . "\n");
            return 1;
        }
    }

    /** @param resource $in */
    private static function read(string $path, mixed $in): string
    {
        if ($path === '-') {
            $text = stream_get_contents($in, Room::MAX_BYTES + 1);
        } else {
            if (!is_file($path) || is_link($path)) {
                throw new RoomError('not a regular file: ' . basename($path));
            }
            if ((int) filesize($path) > Room::MAX_BYTES) {
                throw new RoomError('room file is larger than 64 KB');
            }
            $text = file_get_contents($path, false, null, 0, Room::MAX_BYTES + 1);
        }
        if ($text === false) {
            throw new RoomError('could not read the room file');
        }
        return $text;
    }

    private static function write(string $path, string $html): void
    {
        if (!preg_match('/\.html?$/i', $path) || str_contains($path, "\0")) {
            throw new RoomError('--html file must end in .html');
        }
        if (is_link($path) || (file_exists($path) && !is_file($path))) {
            throw new RoomError('--html must name a regular file, not a link or folder');
        }
        $dir = dirname($path);
        if (!is_dir($dir)) {
            throw new RoomError('--html folder does not exist');
        }
        $tmp = tempnam($dir, '.cutward');
        if ($tmp === false || file_put_contents($tmp, $html) === false || !rename($tmp, $path)) {
            if ($tmp !== false && is_file($tmp)) {
                unlink($tmp);
            }
            throw new RoomError('could not write ' . basename($path));
        }
        chmod($path, 0644);
    }
}
