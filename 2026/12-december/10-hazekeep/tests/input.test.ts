// Sensor maths, and hostile input: fuzzed JSON, prototype keys, symlinks, huge files,
// bad CLI arguments, and script injection through room names in the HTML report.
import { test } from "node:test";
import assert from "node:assert/strict";
import * as fs from "node:fs";
import * as os from "node:os";
import * as path from "node:path";
import { createHash } from "node:crypto";
import { aqi, epaCorrect, qaCheck } from "../src/sensor.js";
import { InputError, inWindow, parseJson, readInputFile, validateScenario, writeOutputFile } from "../src/input.js";
import { Rng } from "../src/rng.js";
import { exampleScenario } from "../src/synth.js";
import { main } from "../src/cli.js";
import { escapeHtml, htmlReport } from "../src/report.js";
import { runFit, runPlan } from "../src/analyse.js";

test("AQI follows the 2024 EPA breakpoints", () => {
  const cases: [number, number][] = [[0, 0], [9.0, 50], [9.1, 51], [35.4, 100], [35.5, 101], [55.4, 150], [125.4, 200], [225.4, 300], [325.4, 500], [12.0, 56]];
  for (const [c, want] of cases) assert.equal(aqi(c).value, want, `pm ${c}`);
  assert.equal(aqi(400).category, 5);
  assert.equal(aqi(NaN).category, -1);
});

test("property: the extended EPA correction is continuous and non-decreasing in the raw reading", () => {
  for (const rh of [10, 50, 90]) {
    for (const b of [30, 50, 210, 260]) assert.ok(Math.abs(epaCorrect(b - 1e-9, rh) - epaCorrect(b + 1e-9, rh)) < 1e-6, `jump at ${b}`);
    let prev = -Infinity;
    for (let pa = 0; pa < 1500; pa += 0.5) {
      const y = epaCorrect(pa, rh);
      assert.ok(y >= prev - 1e-9, `decreasing at ${pa}`);
      prev = y;
    }
  }
});

test("A/B channel check drops readings that disagree by > 5 µg/m³ and > 70 %", () => {
  assert.equal(qaCheck({ a: 10, b: 12, rh: 50 }), "ok");
  assert.equal(qaCheck({ a: 2, b: 6, rh: 50 }), "ok"); // 100 % apart but only 4 µg/m³
  assert.equal(qaCheck({ a: 100, b: 160, rh: 50 }), "ok"); // 60 µg/m³ apart but only 46 %
  assert.equal(qaCheck({ a: 10, b: 40, rh: 50 }), "channels-disagree");
  assert.equal(qaCheck({ a: -1, b: 4, rh: 50 }), "out-of-range");
});

test("daily windows wrap past midnight", () => {
  assert.ok(inWindow(23, 22, 7) && inWindow(3, 22, 7) && !inWindow(12, 22, 7));
  assert.ok(inWindow(30, 5, 7)); // 30 h = 06:00 next day
});

test("the example scenario validates", () => {
  const s = validateScenario(exampleScenario());
  assert.equal(s.zones.length, 6);
  assert.ok(s.qaDropped > 0);
});

test("fuzz: mutated scenarios only ever fail with a clean InputError", () => {
  const rng = new Rng(77);
  const base = JSON.stringify(exampleScenario());
  const nasty: unknown[] = [null, -1, 1e308, "x", [], {}, "__proto__", NaN, true, "a".repeat(500), [1, 2, 3]];
  let rejected = 0;
  for (let k = 0; k < 400; k++) {
    const obj = JSON.parse(base) as Record<string, unknown>;
    // walk to a random node and replace a random field
    let node: unknown = obj;
    for (let depth = 0; depth < 4; depth++) {
      if (typeof node !== "object" || node === null) break;
      const keys = Object.keys(node);
      if (keys.length === 0) break;
      const key = keys[rng.int(keys.length)]!;
      if (depth === 3 || rng.uniform() < 0.35) {
        (node as Record<string, unknown>)[key] = nasty[rng.int(nasty.length)];
        break;
      }
      node = (node as Record<string, unknown>)[key];
    }
    try {
      validateScenario(obj);
    } catch (e) {
      assert.ok(e instanceof InputError, `non-InputError: ${(e as Error).stack}`);
      rejected++;
    }
  }
  assert.ok(rejected > 100);
  // raw byte fuzz of the JSON text
  for (let k = 0; k < 200; k++) {
    const chars = base.slice(0, 2000).split("");
    for (let m = 0; m < 5; m++) chars[rng.int(chars.length)] = String.fromCharCode(rng.int(128));
    try { validateScenario(parseJson(chars.join(""))); } catch (e) { assert.ok(e instanceof InputError); }
  }
});

test("prototype-polluting keys are refused", () => {
  assert.throws(() => parseJson('{"__proto__": {"polluted": 1}}'), InputError);
  assert.throws(() => parseJson('{"a": {"constructor": {"prototype": 1}}}'), InputError);
  assert.equal(({} as Record<string, unknown>)["polluted"], undefined);
});

test("files: symlinks, directories and oversize files are refused; output will not follow a symlink", () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "hazekeep-"));
  try {
    const real = path.join(dir, "real.json");
    fs.writeFileSync(real, "{}");
    const link = path.join(dir, "link.json");
    fs.symlinkSync(real, link);
    assert.throws(() => readInputFile(link), InputError);
    assert.throws(() => readInputFile(dir), InputError);
    assert.throws(() => readInputFile(real, 1), InputError);
    assert.throws(() => readInputFile("bad\0path"), InputError);
    assert.equal(readInputFile(real), "{}");
    const target = path.join(dir, "victim.txt");
    fs.writeFileSync(target, "keep me");
    const outLink = path.join(dir, "out.html");
    fs.symlinkSync(target, outLink);
    assert.throws(() => writeOutputFile(outLink, "overwritten"), InputError);
    assert.equal(fs.readFileSync(target, "utf8"), "keep me");
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

test("CLI: bad arguments exit with code 2 and no stack trace", () => {
  const orig = process.stderr.write.bind(process.stderr);
  const seen: string[] = [];
  (process.stderr as unknown as { write: (s: string) => boolean }).write = (s: string): boolean => { seen.push(s); return true; };
  try {
    assert.equal(main(["fit"]), 2);
    assert.equal(main(["fit", "x.json", "--draws", "abc"]), 2);
    assert.equal(main(["fit", "x.json", "--draws", "99999999"]), 2);
    assert.equal(main(["--evil"]), 2);
    assert.equal(main(["fit", "/nonexistent/file.json"]), 2);
    assert.equal(main(["rm -rf /"]), 2);
  } finally {
    (process.stderr as unknown as { write: typeof orig }).write = orig;
  }
  assert.ok(seen.every((s) => s.startsWith("hazekeep: ") && !s.includes("    at ")));
});

test("HTML report: hostile room names are escaped and the CSP hashes match the inline code", () => {
  const raw = exampleScenario() as { zones: { name: string }[]; name: string };
  raw.zones[0]!.name = `</script><img src=x onerror=alert(1)>`;
  raw.name = `"><script>alert(2)</script>`;
  const s = validateScenario(raw);
  const fr = runFit(s, { chains: 2, warmup: 150, draws: 150, seed: 2 }, 0);
  const pr = runPlan(s, fr.fit.samples, { searchDraws: 4, checkDraws: 6, deadlineMs: 20_000 });
  const html = htmlReport(s, fr, pr);
  assert.ok(!html.includes("<img src=x"));
  assert.ok(!html.includes("<script>alert"));
  assert.equal((html.match(/<script>/g) ?? []).length, 1);
  const style = /<style>([\s\S]*?)<\/style>/.exec(html)![1]!;
  const script = /<script>([\s\S]*?)<\/script>/.exec(html)![1]!;
  const h = (x: string): string => createHash("sha256").update(x).digest("base64");
  assert.ok(html.includes(`style-src 'sha256-${h(style)}'`));
  assert.ok(html.includes(`script-src 'sha256-${h(script)}'`));
  assert.ok(!/style="/.test(html), "inline style attributes would be blocked by the CSP");
  assert.equal(escapeHtml(`<&"'>`), "&lt;&amp;&quot;&#39;&gt;");
});
