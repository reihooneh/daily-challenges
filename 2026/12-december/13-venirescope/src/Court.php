<?php

declare(strict_types=1);

namespace Venirescope;

final class InputError extends \RuntimeException
{
}

/** One cell of the juror funnel: a term, an area and a group, followed through every stage. */
final class Record
{
    /** @param list<int> $counts summoned, then the number still in after each stage */
    public function __construct(
        public readonly int $term,
        public readonly int $area,
        public readonly int $group,
        public readonly array $counts,
    ) {
    }
}

/**
 * A court's juror funnel: who is eligible where, and how many of each group
 * survive each stage from summons to appearance. Parsed from a small,
 * strictly validated text format (see README).
 */
final class Court
{
    public const MAX_BYTES = 2_000_000;
    public const MAX_LINES = 50_000;
    public const MAX_LINE = 4096;
    public const MAX_GROUPS = 8;
    public const MAX_STAGES = 8;
    public const MAX_AREAS = 60;
    public const MAX_TERMS = 200;
    public const MAX_RECORDS = 6000;
    public const MAX_POP = 100_000_000;
    public const MAX_COUNT = 10_000_000;
    private const LABEL = '/^[A-Za-z][A-Za-z0-9_\-]{0,23}$/';
    private const TERM = '/^[A-Za-z0-9][A-Za-z0-9._:\-]{0,23}$/';

    public string $name = 'Unnamed court';
    /** @var list<string> */
    public array $groups = [];
    /** @var list<string> */
    public array $stages = [];
    /** @var list<string> */
    public array $areas = [];
    /** @var list<list<int>> eligible adults [area][group] */
    public array $pop = [];
    /** @var list<string> */
    public array $terms = [];
    /** @var list<Record> */
    public array $records = [];
    public int $venire = 40;
    public int $jury = 12;

    public function groupCount(): int
    {
        return count($this->groups);
    }

    public function areaCount(): int
    {
        return count($this->areas);
    }

    public function stageCount(): int
    {
        return count($this->stages);
    }

    public function groupIndex(string $label): int
    {
        $i = array_search($label, $this->groups, true);
        if ($i === false) {
            throw new InputError("unknown group '" . self::safe($label) . "' (groups are " . implode(', ', $this->groups) . ')');
        }
        return $i;
    }

    /** @return list<float> population share of each group */
    public function popShares(): array
    {
        $g = $this->groupCount();
        $tot = array_fill(0, $g, 0.0);
        foreach ($this->pop as $row) {
            foreach ($row as $j => $n) {
                $tot[$j] += $n;
            }
        }
        $sum = array_sum($tot);
        return array_map(static fn (float $x): float => $x / $sum, $tot);
    }

    /**
     * Total count of each group at each level (0 = summoned, s = after stage s).
     * @return list<list<int>> [level][group]
     */
    public function levelTotals(): array
    {
        $out = array_fill(0, $this->stageCount() + 1, array_fill(0, $this->groupCount(), 0));
        foreach ($this->records as $r) {
            foreach ($r->counts as $lvl => $c) {
                $out[$lvl][$r->group] += $c;
            }
        }
        return $out;
    }

    /** Read a court file from disk: a regular file, not a link, under the size cap. */
    public static function fromFile(string $path): self
    {
        if ($path === '' || str_contains($path, "\0")) {
            throw new InputError('bad file name');
        }
        if (is_link($path) || !is_file($path)) {
            throw new InputError('not a regular file: ' . self::safe($path));
        }
        $size = filesize($path);
        if ($size === false || $size > self::MAX_BYTES) {
            throw new InputError('file is larger than ' . self::MAX_BYTES . ' bytes');
        }
        $fh = @fopen($path, 'rb');
        if ($fh === false) {
            throw new InputError('cannot open ' . self::safe($path));
        }
        $text = stream_get_contents($fh, self::MAX_BYTES + 1);
        fclose($fh);
        if ($text === false) {
            throw new InputError('cannot read ' . self::safe($path));
        }
        return self::parse($text);
    }

    /** Read from an already-open stream (standard input), with the same cap. */
    public static function fromStream($stream): self
    {
        $text = stream_get_contents($stream, self::MAX_BYTES + 1);
        if ($text === false) {
            throw new InputError('cannot read input');
        }
        return self::parse($text);
    }

    public static function parse(string $text): self
    {
        if (strlen($text) > self::MAX_BYTES) {
            throw new InputError('input is larger than ' . self::MAX_BYTES . ' bytes');
        }
        if (str_contains($text, "\0")) {
            throw new InputError('input contains a NUL byte');
        }
        if (!mb_check_encoding($text, 'UTF-8')) {
            throw new InputError('input is not valid UTF-8');
        }
        $lines = preg_split('/\r\n|\n|\r/', $text);
        if ($lines === false || count($lines) > self::MAX_LINES) {
            throw new InputError('too many lines (limit ' . self::MAX_LINES . ')');
        }
        $c = new self();
        $popSeen = [];
        $keys = [];
        $termIndex = [];
        $areaIndex = [];
        foreach ($lines as $i => $raw) {
            $ln = $i + 1;
            if (strlen($raw) > self::MAX_LINE) {
                throw new InputError("line $ln: longer than " . self::MAX_LINE . ' characters');
            }
            $line = trim((string) preg_replace('/#.*$/', '', $raw));
            if ($line === '') {
                continue;
            }
            if (preg_match('/[\x00-\x08\x0B-\x1F\x7F]/', $line)) {
                throw new InputError("line $ln: control characters are not allowed");
            }
            $parts = preg_split('/[\s,]+/', $line);
            $key = strtolower((string) array_shift($parts));
            try {
                switch ($key) {
                    case 'court':
                        $name = trim(substr($line, 5));
                        if ($name === '' || mb_strlen($name) > 120) {
                            throw new InputError('court name must be 1–120 characters');
                        }
                        $c->name = $name;
                        break;
                    case 'groups':
                        if ($c->groups !== []) {
                            throw new InputError('groups given twice');
                        }
                        $c->groups = self::labels($parts, 2, self::MAX_GROUPS, 'groups');
                        break;
                    case 'stages':
                        if ($c->stages !== []) {
                            throw new InputError('stages given twice');
                        }
                        if ($c->records !== []) {
                            throw new InputError('stages must come before records');
                        }
                        $c->stages = self::labels($parts, 1, self::MAX_STAGES, 'stages');
                        break;
                    case 'venire':
                        $c->venire = self::int($parts, 1, 500, 'venire size');
                        break;
                    case 'jury':
                        $c->jury = self::int($parts, 1, 50, 'jury size');
                        break;
                    case 'area':
                        if ($c->groups === []) {
                            throw new InputError('groups must come before areas');
                        }
                        if (count($parts) !== 1 + count($c->groups)) {
                            throw new InputError('area needs a name and one number per group (' . count($c->groups) . ')');
                        }
                        $name = (string) array_shift($parts);
                        if (!preg_match(self::LABEL, $name)) {
                            throw new InputError("bad area name '" . self::safe($name) . "'");
                        }
                        if (isset($areaIndex[$name])) {
                            throw new InputError("area $name given twice");
                        }
                        if (count($c->areas) >= self::MAX_AREAS) {
                            throw new InputError('more than ' . self::MAX_AREAS . ' areas');
                        }
                        $row = [];
                        foreach ($parts as $p) {
                            $row[] = self::number((string) $p, self::MAX_POP, 'population');
                        }
                        $areaIndex[$name] = count($c->areas);
                        $c->areas[] = $name;
                        $c->pop[] = $row;
                        $popSeen[$name] = true;
                        break;
                    case 'record':
                        if ($c->groups === [] || $c->stages === []) {
                            throw new InputError('groups and stages must come before records');
                        }
                        $need = 3 + 1 + count($c->stages);
                        if (count($parts) !== $need) {
                            throw new InputError("record needs term, area, group, summoned and one count per stage ($need fields)");
                        }
                        [$term, $area, $group] = [(string) $parts[0], (string) $parts[1], (string) $parts[2]];
                        if (!preg_match(self::TERM, $term)) {
                            throw new InputError("bad term label '" . self::safe($term) . "'");
                        }
                        if (!isset($areaIndex[$area])) {
                            throw new InputError("record for undeclared area '" . self::safe($area) . "'");
                        }
                        $g = $c->groupIndex($group);
                        $counts = [];
                        for ($k = 3; $k < $need; ++$k) {
                            $counts[] = self::number((string) $parts[$k], self::MAX_COUNT, 'count');
                        }
                        for ($k = 1; $k < count($counts); ++$k) {
                            if ($counts[$k] > $counts[$k - 1]) {
                                throw new InputError('counts must not grow along the funnel (' . $c->stages[$k - 1] . " has {$counts[$k]} > {$counts[$k - 1]})");
                            }
                        }
                        if (!isset($termIndex[$term])) {
                            if (count($c->terms) >= self::MAX_TERMS) {
                                throw new InputError('more than ' . self::MAX_TERMS . ' terms');
                            }
                            $termIndex[$term] = count($c->terms);
                            $c->terms[] = $term;
                        }
                        $dup = "$term|$area|$group";
                        if (isset($keys[$dup])) {
                            throw new InputError("duplicate record for $term $area $group");
                        }
                        $keys[$dup] = true;
                        if (count($c->records) >= self::MAX_RECORDS) {
                            throw new InputError('more than ' . self::MAX_RECORDS . ' records');
                        }
                        $c->records[] = new Record($termIndex[$term], $areaIndex[$area], $g, $counts);
                        break;
                    default:
                        throw new InputError("unknown keyword '" . self::safe($key) . "'");
                }
            } catch (InputError $e) {
                throw new InputError("line $ln: " . $e->getMessage(), 0, $e);
            }
        }
        $c->check();
        return $c;
    }

    private function check(): void
    {
        if ($this->groups === []) {
            throw new InputError('no groups line');
        }
        if ($this->stages === []) {
            throw new InputError('no stages line');
        }
        if ($this->areas === []) {
            throw new InputError('no areas');
        }
        if ($this->records === []) {
            throw new InputError('no records');
        }
        if ($this->jury > $this->venire) {
            throw new InputError('jury is larger than the venire');
        }
        foreach ($this->groups as $g => $label) {
            $s = 0;
            foreach ($this->pop as $row) {
                $s += $row[$g];
            }
            if ($s <= 0) {
                throw new InputError("group $label has no eligible population");
            }
        }
        foreach ($this->records as $r) {
            if ($r->counts[0] > 0 && $this->pop[$r->area][$r->group] === 0) {
                throw new InputError('people of group ' . $this->groups[$r->group] . ' were summoned in ' . $this->areas[$r->area] . ', where the population says there are none');
            }
        }
        $last = array_sum(array_map(static fn (Record $r): int => $r->counts[count($r->counts) - 1], $this->records));
        if ($last <= 0) {
            throw new InputError('nobody reached the last stage, so there is nothing to compare');
        }
    }

    /**
     * @param list<string> $parts
     * @return list<string>
     */
    private static function labels(array $parts, int $min, int $max, string $what): array
    {
        $parts = array_values(array_filter($parts, static fn ($p): bool => $p !== ''));
        if (count($parts) < $min || count($parts) > $max) {
            throw new InputError("$what: give $min to $max names");
        }
        foreach ($parts as $p) {
            if (!preg_match(self::LABEL, (string) $p)) {
                throw new InputError("$what: bad name '" . self::safe((string) $p) . "' (letters, digits, _ and -, up to 24)");
            }
        }
        if (count(array_unique($parts)) !== count($parts)) {
            throw new InputError("$what: names must be different");
        }
        return array_map('strval', $parts);
    }

    /** @param list<string> $parts */
    private static function int(array $parts, int $lo, int $hi, string $what): int
    {
        if (count($parts) !== 1) {
            throw new InputError("$what needs one number");
        }
        $v = self::number((string) $parts[0], $hi, $what);
        if ($v < $lo) {
            throw new InputError("$what must be at least $lo");
        }
        return $v;
    }

    private static function number(string $s, int $max, string $what): int
    {
        if (!preg_match('/^\d{1,9}$/', $s)) {
            throw new InputError("$what '" . self::safe($s) . "' is not a whole number");
        }
        $v = (int) $s;
        if ($v > $max) {
            throw new InputError("$what $v is above the limit $max");
        }
        return $v;
    }

    /** Make untrusted text safe to echo in an error message. */
    public static function safe(string $s): string
    {
        $s = (string) preg_replace('/[^\x20-\x7E]/', '?', $s);
        return strlen($s) > 40 ? substr($s, 0, 40) . '…' : $s;
    }

    /** Write the court back out in its own format (used by the simulator). */
    public function toText(): string
    {
        $o = "court {$this->name}\n";
        $o .= 'groups ' . implode(' ', $this->groups) . "\n";
        $o .= 'stages ' . implode(' ', $this->stages) . "\n";
        $o .= "venire {$this->venire}\njury {$this->jury}\n\n# eligible adults by area: " . implode(' ', $this->groups) . "\n";
        foreach ($this->areas as $a => $name) {
            $o .= "area $name " . implode(' ', $this->pop[$a]) . "\n";
        }
        $o .= "\n# record term area group summoned " . implode(' ', $this->stages) . "\n";
        foreach ($this->records as $r) {
            $o .= 'record ' . $this->terms[$r->term] . ' ' . $this->areas[$r->area] . ' ' . $this->groups[$r->group] . ' ' . implode(' ', $r->counts) . "\n";
        }
        return $o;
    }
}
