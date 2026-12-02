// Rate laws: how fast the microbes eat (temperature and oxygen), and how fast heat kills pathogens.

/**
 * Cardinal temperature model with inflection (Rosso et al. 1993), as used for compost
 * by Richard & Walker (2006). Returns a growth factor in [0, 1], exactly 1 at tOpt,
 * 0 at or outside [tMin, tMax].
 */
export function ctmi(T, tMin, tOpt, tMax) {
  if (!(T > tMin && T < tMax)) return 0;
  const num = (T - tMax) * (T - tMin) * (T - tMin);
  const den = (tOpt - tMin) * ((tOpt - tMin) * (T - tOpt) - (tOpt - tMax) * (tOpt + tMin - 2 * T));
  const g = num / den;
  return g > 0 ? (g > 1 ? 1 : g) : 0;
}

/** Monod (Michaelis-Menten) oxygen limitation; c and kO are O2 volume fractions. */
export function monod(c, kO) {
  return c > 0 ? c / (kO + c) : 0;
}

/**
 * Thermal death: decimal reduction time D(T) = dRef * 10^((tRef - T)/z) hours
 * (Bigelow 1921). Returns log10 reductions per hour at temperature T.
 */
export function logKillRate(T, kill) {
  return 1 / (kill.dRefHours * Math.pow(10, (kill.tRef - T) / kill.z));
}

// Physical constants for the energy and oxygen balances (Haug 1993, "The Practical
// Handbook of Compost Engineering", ch. 4 and 8; rounded).
export const HEAT_PER_KG_VS = 2.0e7;      // J released per kg volatile solids oxidised
export const O2_MOL_PER_KG_VS = 40;       // mol O2 consumed per kg VS (~1.3 kg O2/kg VS)
export const GAS_MOL_PER_M3 = 41;         // mol of gas per m^3 of pore air at ~20-60 C
export const AIR_O2 = 0.209;              // O2 volume fraction in fresh air
export const WATER_CP = 4186;             // J/(kg K)
export const SOLIDS_CP = 1200;            // J/(kg K), dry organic solids

/** Volumetric heat capacity of moist compost, J/(m^3 K). */
export function heatCapacity(bulkDensity, moisture) {
  return bulkDensity * (moisture * WATER_CP + (1 - moisture) * SOLIDS_CP);
}
