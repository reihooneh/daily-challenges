#!/usr/bin/env node
// Command line. Every argument is validated; errors print one line and exit 2.

import { realpathSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { runFit, runPlan } from "./analyse.js";
import { bench } from "./bench.js";
import { InputError, loadScenario, writeOutputFile, type Scenario } from "./input.js";
import { cleanRoomText, f, fitText, htmlReport, planText, stripsText, table } from "./report.js";
import { aqi, qaCheck } from "./sensor.js";
import { exampleScenario } from "./synth.js";
import { validate } from "./validate.js";
import { PARAM_NAMES } from "./model.js";
import { mean } from "./rng.js";

const HELP = `hazekeep — keep wildfire smoke out of the air your household breathes

usage: hazekeep <command> [file] [options]

commands
  example   --out FILE            write the worked example home (JSON) to FILE
  correct   FILE                  sensor quality checks, EPA correction and AQI hours
  fit       FILE                  learn how smoke enters each room (Bayesian, with checks)
  forecast  FILE                  every room through the design smoke episode, hour by hour
  plan      FILE                  the best purifiers, rooms and speeds within your limits
  cleanroom FILE                  CADR each room needs to be a clean-air room
  report    FILE --out FILE.html  everything above as a single HTML page
  validate  [--homes N]           recover known truths from synthetic homes (coverage check)
  bench                           timings of the main algorithms

options
  --seed N       random seed (default 1)
  --draws N      kept draws per chain, 100..20000 (default 2000; warm-up is the same)
  --holdout F    share of the log held back to test forecasts, 0..0.5 (default 0.2 for fit/report)
  --deadline S   time limit for the plan search, seconds (default 120)
`;

interface Opts {
  seed: number;
  draws: number;
  holdout: number | null;
  out: string | null;
  homes: number;
  deadline: number;
}

function parseArgs(argv: readonly string[]): { cmd: string; file: string | null; opts: Opts } {
  if (argv.length > 20) throw new InputError("too many arguments");
  const opts: Opts = { seed: 1, draws: 2000, holdout: null, out: null, homes: 20, deadline: 120 };
  const pos: string[] = [];
  const numArg = (v: string | undefined, name: string, lo: number, hi: number, integer: boolean): number => {
    if (v === undefined || !/^[0-9]+(\.[0-9]+)?$/.test(v)) throw new InputError(`${name} needs a number`);
    const x = Number(v);
    if (x < lo || x > hi || (integer && !Number.isInteger(x))) throw new InputError(`${name} must be ${integer ? "a whole number " : ""}in ${lo}..${hi}`);
    return x;
  };
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i]!;
    switch (a) {
      case "--seed": opts.seed = numArg(argv[++i], a, 0, 2 ** 31 - 1, true); break;
      case "--draws": opts.draws = numArg(argv[++i], a, 100, 20000, true); break;
      case "--holdout": opts.holdout = numArg(argv[++i], a, 0, 0.5, false); break;
      case "--homes": opts.homes = numArg(argv[++i], a, 1, 500, true); break;
      case "--deadline": opts.deadline = numArg(argv[++i], a, 1, 3600, false); break;
      case "--out": {
        const v = argv[++i];
        if (v === undefined || v.startsWith("-")) throw new InputError("--out needs a file name");
        opts.out = v;
        break;
      }
      case "-h": case "--help": pos.unshift("help"); break;
      default:
        if (a.startsWith("-")) throw new InputError(`unknown option ${a}`);
        pos.push(a);
    }
  }
  return { cmd: pos[0] ?? "help", file: pos[1] ?? null, opts };
}

function need(file: string | null): Scenario {
  if (!file) throw new InputError("this command needs a scenario file");
  return loadScenario(file);
}

function mcmc(o: Opts): { chains: number; warmup: number; draws: number; seed: number; deadlineMs: number } {
  return { chains: 4, warmup: o.draws, draws: o.draws, seed: o.seed, deadlineMs: 15 * 60_000 };
}

function correct(s: Scenario): string {
  const out: string[] = [];
  out.push(`${s.name}: ${s.outdoor.length} steps of ${s.stepMin} min; ${s.qaDropped} raw readings dropped by the A/B channel check.`);
  const rows: string[][] = [];
  const hours = (xs: Float64Array): number[] => {
    const h = new Array<number>(7).fill(0);
    for (const x of xs) {
      const c = aqi(x).category;
      h[c < 0 ? 6 : c]! += s.stepMin / 60;
    }
    return h;
  };
  const add = (name: string, xs: Float64Array): void => {
    const h = hours(xs);
    const good = Array.from(xs).filter(Number.isFinite);
    rows.push([name, f(mean(good)), f(Math.max(...good), 0), ...h.map((v) => f(v, 1))]);
  };
  add("outdoor", s.outdoor);
  for (const x of s.sensors) add(s.zones[x.zone]!.name, x.pm25);
  out.push(table(["series", "mean", "max", "good", "mod", "usg", "unh", "v.unh", "haz", "gap"], rows, [false, ...new Array<boolean>(9).fill(true)]));
  out.push("Hours in each AQI-equivalent category (US EPA 2024 breakpoints; one-hour values, not the official 24-hour index).");
  void qaCheck;
  return out.join("\n");
}

export function main(argv: readonly string[]): number {
  try {
    const { cmd, file, opts } = parseArgs(argv);
    const log = (x: string): void => { process.stdout.write(x + "\n"); };
    switch (cmd) {
      case "help": log(HELP); return 0;
      case "example": {
        if (!opts.out) throw new InputError("example needs --out FILE");
        writeOutputFile(opts.out, JSON.stringify(exampleScenario(opts.seed === 1 ? 2026 : opts.seed), null, 1) + "\n");
        log(`wrote ${opts.out}`);
        return 0;
      }
      case "correct": log(correct(need(file))); return 0;
      case "fit": {
        const s = need(file);
        log(fitText(s, runFit(s, mcmc(opts), opts.holdout ?? 0.2)));
        return 0;
      }
      case "forecast": case "plan": case "cleanroom": case "report": {
        const s = need(file);
        const fr = runFit(s, mcmc(opts), opts.holdout ?? (cmd === "report" ? 0.2 : 0));
        const pr = runPlan(s, fr.fit.samples, { searchDraws: 16, checkDraws: 40, deadlineMs: opts.deadline * 1000 });
        if (cmd === "forecast") log(stripsText(s, pr));
        if (cmd === "plan") { log(planText(s, pr)); log(""); log(stripsText(s, pr)); }
        if (cmd === "cleanroom") log(cleanRoomText(s, pr));
        if (cmd === "report") {
          if (!opts.out) throw new InputError("report needs --out FILE.html");
          writeOutputFile(opts.out, htmlReport(s, fr, pr));
          log(fitText(s, fr)); log(""); log(planText(s, pr)); log(""); log(cleanRoomText(s, pr));
          log(`\nwrote ${opts.out}`);
        }
        return 0;
      }
      case "validate": {
        const r = validate(opts.homes, opts.seed, Math.min(opts.draws, 1000));
        log(`Synthetic homes: ${r.homes} (truth drawn from the prior), ${f(r.seconds, 1)} s`);
        log(table(["parameter", "in 50% interval", "in 90% interval"], PARAM_NAMES.map((n, i) => [n, `${f(100 * r.cover50[i]!, 0)} %`, `${f(100 * r.cover90[i]!, 0)} %`]), [false, true, true]));
        log(`Infiltration factor of the sensor room: mean absolute error ${f(r.finfErrBayes, 3)} (Hazekeep) vs ${f(r.finfErrAllen, 3)} (Allen et al. 2003 regression); truth inside the 90 % interval ${f(100 * r.finfCover90, 0)} %.`);
        return 0;
      }
      case "bench": log(bench()); return 0;
      default: throw new InputError(`unknown command ${JSON.stringify(cmd.slice(0, 40))}; try --help`);
    }
  } catch (e) {
    const msg = e instanceof InputError ? e.message : `internal error: ${(e as Error).message}`;
    process.stderr.write(`hazekeep: ${msg}\n`);
    return 2;
  }
}

// Run only when executed directly, not when imported by tests.
function isMain(): boolean {
  try {
    return process.argv[1] !== undefined && realpathSync(process.argv[1]) === realpathSync(fileURLToPath(import.meta.url));
  } catch {
    return false;
  }
}
if (isMain()) process.exitCode = main(process.argv.slice(2));
