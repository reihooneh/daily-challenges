// Turning low-cost sensor readings into PM2.5 you can trust, and naming the result.
//
// PurpleAir-style sensors (two Plantower laser counters, channels A and B) read
// smoke far too high. The US EPA correction (Barkjohn, Gantt & Clements 2021,
// Atmos. Meas. Tech. 14:4617) fixes ordinary air; the extended version used on
// the AirNow Fire and Smoke Map (Barkjohn et al. 2022, Sensors 22:9669) keeps it
// right into heavy smoke, where the sensors respond non-linearly.

export interface RawReading {
  /** PM2.5 cf_1 from channel A (µg/m³). */
  readonly a: number;
  /** PM2.5 cf_1 from channel B (µg/m³), or NaN for a single-channel sensor. */
  readonly b: number;
  /** Relative humidity, percent. */
  readonly rh: number;
}

export type QaVerdict = "ok" | "channels-disagree" | "out-of-range" | "missing";

/**
 * Channel agreement check from Barkjohn et al. (2021): a reading is dropped when
 * A and B differ by more than 5 µg/m³ AND by more than 70 % of their mean.
 */
export function qaCheck(r: RawReading): QaVerdict {
  if (!Number.isFinite(r.a) || !Number.isFinite(r.rh)) return "missing";
  if (r.a < 0 || r.a > 5000 || r.rh < 0 || r.rh > 100) return "out-of-range";
  if (Number.isFinite(r.b)) {
    if (r.b < 0 || r.b > 5000) return "out-of-range";
    const diff = Math.abs(r.a - r.b);
    const mean = (r.a + r.b) / 2;
    const pct = mean > 0 ? diff / mean : 0;
    if (diff > 5 && pct > 0.7) return "channels-disagree";
  }
  return "ok";
}

/** Extended US-EPA correction. `pa` is the channel-averaged cf_1 reading. */
export function epaCorrect(pa: number, rh: number): number {
  let y: number;
  if (pa < 30) {
    y = 0.524 * pa - 0.0862 * rh + 5.75;
  } else if (pa < 50) {
    const w = pa / 20 - 3 / 2;
    y = (0.786 * w + 0.524 * (1 - w)) * pa - 0.0862 * rh + 5.75;
  } else if (pa < 210) {
    y = 0.786 * pa - 0.0862 * rh + 5.75;
  } else if (pa < 260) {
    const w = pa / 50 - 21 / 5;
    y = (0.69 * w + 0.786 * (1 - w)) * pa - 0.0862 * rh * (1 - w) + 2.966 * w + 5.75 * (1 - w) + 8.84e-4 * pa * pa * w;
  } else {
    y = 2.966 + 0.69 * pa + 8.84e-4 * pa * pa;
  }
  return Math.max(0, y);
}

export interface Corrected {
  readonly pm25: number; // NaN when dropped
  readonly verdict: QaVerdict;
}

export function correctReading(r: RawReading): Corrected {
  const verdict = qaCheck(r);
  if (verdict !== "ok") return { pm25: NaN, verdict };
  const pa = Number.isFinite(r.b) ? (r.a + r.b) / 2 : r.a;
  return { pm25: epaCorrect(pa, r.rh), verdict };
}

// AQI breakpoints for PM2.5 after the US EPA's February 2024 revision
// (40 CFR Part 58, Appendix G). Concentrations are truncated to 0.1 µg/m³.
const BREAKS: readonly (readonly [number, number, number, number, string])[] = [
  [0.0, 9.0, 0, 50, "Good"],
  [9.1, 35.4, 51, 100, "Moderate"],
  [35.5, 55.4, 101, 150, "Unhealthy for sensitive groups"],
  [55.5, 125.4, 151, 200, "Unhealthy"],
  [125.5, 225.4, 201, 300, "Very unhealthy"],
  [225.5, 325.4, 301, 500, "Hazardous"],
];

export const AQI_NAMES = BREAKS.map((b) => b[4]);

/** AQI-equivalent of a concentration, and its category index 0..5. */
export function aqi(pm25: number): { value: number; category: number; name: string } {
  if (!Number.isFinite(pm25)) return { value: NaN, category: -1, name: "no data" };
  const c = Math.floor(Math.max(0, pm25) * 10) / 10;
  for (let i = 0; i < BREAKS.length; i++) {
    const [cl, ch, il, ih, name] = BREAKS[i]!;
    if (c <= ch) {
      const lo = Math.max(cl, 0);
      return { value: Math.round(((ih - il) / (ch - lo)) * (c - lo) + il), category: i, name };
    }
  }
  return { value: 500, category: 5, name: "Beyond the index" };
}

/** WHO 2021 air quality guideline values for PM2.5 (µg/m³). */
export const WHO_24H = 15;
export const WHO_ANNUAL = 5;
