<?php

declare(strict_types=1);

namespace Venirescope;

/** Plain-text tables and charts for the terminal. */
final class TextReport
{
    /**
     * @param list<string> $head
     * @param list<list<string>> $rows
     * @param string $align one letter per column: l or r
     */
    public static function table(array $head, array $rows, string $align = ''): string
    {
        $w = [];
        foreach (array_merge([$head], $rows) as $row) {
            foreach ($row as $i => $cell) {
                $w[$i] = max($w[$i] ?? 0, mb_strlen($cell));
            }
        }
        $line = static function (array $row) use ($w, $align): string {
            $out = [];
            foreach ($w as $i => $width) {
                $cell = $row[$i] ?? '';
                $pad = $width - mb_strlen($cell);
                $out[] = (($align[$i] ?? ($i === 0 ? 'l' : 'r')) === 'l') ? $cell . str_repeat(' ', $pad) : str_repeat(' ', $pad) . $cell;
            }
            return '  ' . rtrim(implode('  ', $out));
        };
        $s = $line($head) . "\n  " . str_repeat('─', array_sum($w) + 2 * (count($w) - 1)) . "\n";
        foreach ($rows as $r) {
            $s .= $line($r) . "\n";
        }
        return $s;
    }

    public static function bar(float $v, float $max, int $width): string
    {
        if (!($max > 0) || !is_finite($v)) {
            return '';
        }
        $eighths = (int) round(max(0.0, min(1.0, $v / $max)) * $width * 8);
        $blocks = ['', '▏', '▎', '▍', '▌', '▋', '▊', '▉'];
        return str_repeat('█', intdiv($eighths, 8)) . $blocks[$eighths % 8];
    }

    /** A bar that grows left of the axis for negative values and right for positive. */
    public static function signedBar(float $v, float $maxAbs, int $half): string
    {
        $n = $maxAbs > 0 ? (int) round(min(1.0, abs($v) / $maxAbs) * $half) : 0;
        $left = $v < 0 ? str_repeat(' ', $half - $n) . str_repeat('▆', $n) : str_repeat(' ', $half);
        $right = $v > 0 ? str_repeat('▆', $n) . str_repeat(' ', $half - $n) : str_repeat(' ', $half);
        return $left . '│' . $right;
    }

    /** Pad to a width in characters (sprintf pads in bytes). */
    public static function pad(string $s, int $w): string
    {
        return $s . str_repeat(' ', max(0, $w - mb_strlen($s)));
    }

    public static function pct(float $x, int $d = 1): string
    {
        return is_finite($x) ? number_format(100 * $x, $d) . '%' : '—';
    }

    public static function num(float $x, int $d = 2): string
    {
        return is_finite($x) ? number_format($x, $d) : '—';
    }

    public static function pval(float $p): string
    {
        if (!is_finite($p)) {
            return '—';
        }
        if ($p < 1e-300) {
            return '< 1e-300';
        }
        return $p < 1e-4 ? sprintf('%.1e', $p) : number_format($p, 4);
    }

    public static function check(Court $c): string
    {
        $tot = $c->levelTotals();
        $s = "{$c->name}\n";
        $s .= sprintf("  %d groups, %d areas, %d stages, %d terms, %d records; venire %d, jury %d\n\n", $c->groupCount(), $c->areaCount(), $c->stageCount(), count($c->terms), count($c->records), $c->venire, $c->jury);
        $head = array_merge(['level'], $c->groups, ['total']);
        $rows = [];
        foreach (array_merge(['summoned'], $c->stages) as $l => $name) {
            $rows[] = array_merge([$name], array_map('strval', $tot[$l]), [(string) array_sum($tot[$l])]);
        }
        $pi = $c->popShares();
        $rows[] = array_merge(['eligible share'], array_map(static fn (float $x): string => self::pct($x), $pi), ['']);
        $s .= self::table($head, $rows);
        $warn = [];
        if (count($c->terms) < 4) {
            $warn[] = 'fewer than 4 terms: term-to-term variation cannot be checked, so intervals may be too narrow';
        }
        foreach ($c->groups as $g => $name) {
            if ($tot[$c->stageCount()][$g] < 20) {
                $warn[] = "only {$tot[$c->stageCount()][$g]} $name jurors reached the last stage: estimates for this group are weak";
            }
        }
        foreach ($warn as $w) {
            $s .= "\n  ! $w";
        }
        return $s . ($warn ? "\n" : "\n  Input looks complete.\n");
    }

    public static function funnel(Analysis $an): string
    {
        $c = $an->court;
        $s = "Juror funnel — {$c->name}\n\n";
        $rows = [];
        foreach ($an->fit->fits as $i => $f) {
            $rows[] = [
                $c->stages[$i],
                (string) $f->nObs,
                $f->isBinomial() ? 'none (binomial)' : 'κ = ' . self::num($f->kappa, 0),
                self::num($f->lrOverdispersion, 1),
                self::pval($f->pOverdispersion),
                self::num($f->designEffect, 2),
                $f->converged ? 'yes' : 'NO',
            ];
        }
        $s .= self::table(['stage', 'cells', 'overdispersion', 'LR', 'p', 'design eff.', 'converged'], $rows);
        $s .= sprintf("\n  Summons mix varies %s× more from term to term than chance (used to widen the summons intervals).\n\n", self::num($an->fit->summonsDispersion, 2));
        // Pass rate per group per stage, weighted by eligible population.
        $s .= "  Chance of getting through each stage (model, averaged over areas by eligible adults)\n";
        $head = array_merge(['stage'], $c->groups);
        $rows = [];
        foreach ($an->point['pass'] as $i => $m) {
            $row = [$c->stages[$i]];
            foreach ($c->groups as $g => $_) {
                $num = $den = 0.0;
                foreach ($c->pop as $a => $pr) {
                    $num += $pr[$g] * $m[$a][$g];
                    $den += $pr[$g];
                }
                $row[] = self::pct($num / $den);
            }
            $rows[] = $row;
        }
        $s .= self::table($head, $rows) . "\n";
        $lv = $an->levels();
        $s .= "  Each group's share as the funnel narrows (observed; model 90% band in brackets)\n";
        $pi = $c->popShares();
        foreach ($c->groups as $g => $name) {
            $s .= sprintf("\n  %s — eligible %s\n", $name, self::pct($pi[$g]));
            foreach (array_merge(['summoned'], $c->stages) as $l => $stage) {
                $o = $lv['observed'][$l][$g];
                $s .= sprintf("    %-12s %s %6s  [%s – %s]\n", $stage, self::pad(self::bar($o / $pi[$g], 1.5, 30), 31), self::pct($o), self::pct($lv['lo'][$l][$g]), self::pct($lv['hi'][$l][$g]));
            }
        }
        return $s . "\n  Bars are drawn to the same scale: a full bar is 1.5× the group's eligible share.\n";
    }

    public static function disparity(Analysis $an): string
    {
        $c = $an->court;
        $s = "Representation of each group among appearing jurors — {$c->name}\n\n";
        $rows = [];
        foreach ($an->classical() as $r) {
            $rows[] = [
                (string) $r['group'],
                self::pct((float) $r['population_share']),
                self::pct((float) $r['juror_share']),
                self::pct((float) $r['absolute_disparity']),
                self::pct((float) $r['comparative_disparity'], 0),
                self::num((float) $r['sd_z'], 2),
                self::pval(min((float) $r['p_exact_under'], (float) $r['p_exact_over'])),
                self::num((float) $r['dispersion'], 1),
                self::num((float) $r['quasi_z'], 2),
                self::pval((float) $r['p_quasi']),
                self::num((float) $r['venire_seat_gap'], 1),
            ];
        }
        $s .= "  The measures courts use (Duren, Castaneda) — and what term-to-term noise does to them\n";
        $s .= self::table(['group', 'eligible', 'jurors', 'abs. disp.', 'comp. disp.', 'SD z', 'exact p', 'disp. φ', 'quasi z', 'quasi p', 'seats/venire'], $rows);
        $s .= "\n  'SD z' assumes every juror is an independent coin flip; 'quasi z' divides it by √φ, the\n  term-to-term dispersion, which is what keeps false alarms near 5% (see validation).\n\n";
        $rows = [];
        foreach ($an->model() as $m) {
            $rows[] = [
                (string) $m['group'],
                self::num((float) $m['rr'], 3),
                self::num((float) $m['rr_lo'], 3) . ' – ' . self::num((float) $m['rr_hi'], 3),
                self::pct((float) $m['p_under'], 0),
                self::verdict((float) $m['rr_lo'], (float) $m['rr_hi']),
            ];
        }
        $s .= "  Representation ratio (share of jurors ÷ share of eligible adults), from the funnel model\n";
        $s .= self::table(['group', 'ratio', '90% interval', 'P(ratio < 1)', 'reading'], $rows, 'lrrrl');
        return $s;
    }

    public static function verdict(float $lo, float $hi): string
    {
        return match (true) {
            $hi < 0.9 => 'clearly under-represented',
            $hi < 1.0 => 'under-represented',
            $lo > 1.1 => 'clearly over-represented',
            $lo > 1.0 => 'over-represented',
            default => 'no clear gap',
        };
    }

    public static function decompose(Analysis $an, ?int $only, bool $split): string
    {
        $c = $an->court;
        $sh = $an->shapley();
        $pi = $c->popShares();
        $s = "Where each group is lost — Shapley shares of the log representation ratio — {$c->name}\n";
        $s .= "  Negative = this stage pushes the group's share down. Stages add up to the total exactly.\n";
        $maxAbs = 1e-9;
        foreach ($sh['phi'] as $row) {
            foreach ($row as $v) {
                $maxAbs = max($maxAbs, abs($v));
            }
        }
        $model = $an->model();
        foreach ($c->groups as $g => $name) {
            if ($only !== null && $only !== $g) {
                continue;
            }
            $total = log((float) $model[$g]['rr']);
            $s .= sprintf("\n  %s: eligible %s → jurors %s (ratio %s, ln %s)\n", $name, self::pct($pi[$g]), self::pct((float) $model[$g]['model_share']), self::num((float) $model[$g]['rr'], 3), self::num($total, 3));
            foreach ($sh['players'] as $i => $p) {
                $v = $sh['phi'][$i][$g];
                $s .= sprintf("    %-12s %s %+7.3f  ×%.3f  [%+.3f, %+.3f]\n", $p, self::signedBar($v, $maxAbs, 14), $v, exp($v), $sh['lo'][$i][$g], $sh['hi'][$i][$g]);
            }
        }
        if ($split) {
            $sp = $an->shapleySplit();
            $s .= "\n  Each stage split into its group part (same area, different group) and its area part\n";
            $s .= $sp['se'] === null ? "  (exact over every coalition)\n" : "  (sampled orderings; ± is one standard error)\n";
            $head = array_merge(['player'], $c->groups);
            $rows = [];
            foreach ($sp['players'] as $i => $p) {
                $row = [$p];
                foreach ($c->groups as $g => $_) {
                    $row[] = sprintf('%+.3f', $sp['phi'][$i][$g]) . ($sp['se'] !== null ? sprintf(' ±%.3f', $sp['se'][$i][$g]) : '');
                }
                $rows[] = $row;
            }
            $s .= self::table($head, $rows);
        }
        return $s;
    }

    public static function panels(Analysis $an): string
    {
        $c = $an->court;
        $s = "What the gap means on a real panel — {$c->name}\n\n";
        $rows = [];
        foreach ($an->panels() as $p) {
            $rows[] = [
                (string) $p['group'],
                self::num(Disparity::pmfMean($p['venire']), 1) . ' (fair ' . self::num(Disparity::pmfMean($p['venire_fair']), 1) . ')',
                Disparity::pmfQuantile($p['venire'], 0.05) . '–' . Disparity::pmfQuantile($p['venire'], 0.95),
                self::pct($p['jury'][0]) . ' (fair ' . self::pct($p['jury_fair'][0]) . ')',
            ];
        }
        $s .= self::table(['group', "members on a venire of {$c->venire}", '90% range', "jury of {$c->jury} with none"], $rows);
        foreach ($an->panels() as $p) {
            $s .= "\n  {$p['group']}: members on a jury of {$c->jury} (▓ this court, ░ a fair draw)\n";
            $max = max(max($p['jury']), max($p['jury_fair']));
            foreach ($p['jury'] as $k => $v) {
                if ($v < 0.002 && $p['jury_fair'][$k] < 0.002) {
                    continue;
                }
                $s .= sprintf("    %2d  %s %6s\n        %s %6s\n", $k, self::pad(str_replace('█', '▓', self::bar($v, $max, 24)), 25), self::pct($v), self::pad(str_replace('█', '░', self::bar($p['jury_fair'][$k], $max, 24)), 25), self::pct($p['jury_fair'][$k]));
            }
        }
        return $s;
    }

    /** @param array<string, mixed> $r */
    public static function remedy(Analysis $an, array $r): string
    {
        $c = $an->court;
        $s = sprintf("Summons plan — %s\n  Budget %s summonses a term, %s appearing jurors needed a term.\n\n", $c->name, number_format($r['budget']), number_format($r['jurors'], 0));
        $head = ['area', 'eligible', 'status quo', 'proportional', 'optimised', 'floor', 'cap'];
        $rows = [];
        foreach ($c->areas as $a => $name) {
            $rows[] = [
                $name,
                number_format(array_sum($c->pop[$a])),
                number_format($r['plans']['status quo']['x'][$a]),
                number_format($r['plans']['proportional']['x'][$a]),
                number_format($r['plans']['optimised']['x'][$a]),
                number_format($r['floor'][$a]),
                number_format($r['cap'][$a]),
            ];
        }
        $s .= self::table($head, $rows);
        $s .= "\n  Expected share of appearing jurors (90% band) and distance from a fair panel\n";
        $pi = $c->popShares();
        $head = array_merge(['plan', 'summonses', 'jurors'], $c->groups, ['χ² loss']);
        $rows = [array_merge(['eligible', '', ''], array_map(static fn (float $x): string => self::pct($x), $pi), [''])];
        foreach ($r['plans'] as $name => $p) {
            $row = [$name, number_format($p['used']), number_format($p['outcome']['total'], 0)];
            foreach ($c->groups as $g => $_) {
                $row[] = self::pct($p['outcome']['share'][$g]) . ' [' . self::pct($p['outcome']['share_lo'][$g], 0) . '–' . self::pct($p['outcome']['share_hi'][$g], 0) . ']';
            }
            $row[] = self::num($p['loss'], 2);
            $rows[] = $row;
        }
        $s .= self::table($head, $rows);
        $s .= sprintf("\n  Solver: FISTA, %d iterations, KKT residual %.1e; whole-summons rounding with exchange moves.\n", $r['continuous']['iterations'], $r['continuous']['kkt']);
        $s .= "  Every area keeps at least its floor, so nobody is dropped from the pool.\n";
        $s .= "  Areas are targeted, never people by group. Check the plan against your jurisdiction's jury law.\n";
        return $s;
    }

    /** @param array<string, mixed> $v */
    public static function validation(array $v): string
    {
        $s = "Validation on synthetic courts with a known truth ({$v['reps']} random courts + {$v['reps']} fair courts)\n\n";
        [$l1, $h1] = Validation::wilson($v['rr_coverage'], $v['rr_intervals']);
        [$l2, $h2] = Validation::wilson($v['shapley_coverage'], $v['shapley_intervals']);
        $rows = [
            ['90% intervals for the representation ratio holding the truth', self::pct($v['rr_coverage']) . " of {$v['rr_intervals']}", self::pct($l1) . '–' . self::pct($h1)],
            ['90% intervals for each stage\'s Shapley share holding the truth', self::pct($v['shapley_coverage']) . " of {$v['shapley_intervals']}", self::pct($l2) . '–' . self::pct($h2)],
            ['mean error of the ratio: model', self::num($v['rr_mae_model'], 4), ''],
            ['mean error of the ratio: raw observed shares', self::num($v['rr_mae_raw'], 4), ''],
            ['mean error of a stage\'s Shapley share (log units)', self::num($v['shapley_mae'], 4), ''],
            ['false alarms on fair courts: SD test (target 5%)', self::pct($v['false_alarm_sd']), ''],
            ['false alarms on fair courts: quasi-likelihood test', self::pct($v['false_alarm_quasi']), ''],
            ['false alarms on fair courts: model 95% interval', self::pct($v['false_alarm_model']), ''],
            ['χ² distance from fair (median, judged on the truth): status quo', self::num($v['loss_status_quo'], 2), ''],
            ['                                                     proportional', self::num($v['loss_proportional'], 2), ''],
            ['                                                     optimised', self::num($v['loss_optimised'], 2), ''],
            ['courts where the optimised plan beat the status quo', "{$v['plans_improved']} of {$v['reps']}", ''],
        ];
        return $s . self::table(['check', 'result', '95% CI'], $rows, 'lrr');
    }
}
