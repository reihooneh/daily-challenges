// Finding the posterior mode and the curvature around it.
//
// BFGS with a backtracking Armijo line search (Nocedal & Wright 2006, Alg. 6.1 and
// 3.1) on central-difference gradients, then a finite-difference Hessian at the mode.
// Its inverse is the Laplace approximation to the posterior covariance (Tierney &
// Kadane 1986), which gives the sampler a well-shaped first proposal and well-spread
// starting points instead of wandering for thousands of steps.

import { cholesky, eye, solve, zeros, type Mat } from "./linalg.js";

export function gradient(f: (x: Float64Array) => number, x: Float64Array, h = 1e-4): Float64Array {
  const g = new Float64Array(x.length);
  for (let i = 0; i < x.length; i++) {
    const xp = Float64Array.from(x), xm = Float64Array.from(x);
    xp[i]! += h; xm[i]! -= h;
    g[i] = (f(xp) - f(xm)) / (2 * h);
  }
  return g;
}

export interface MinResult {
  readonly x: Float64Array;
  readonly fx: number;
  readonly iterations: number;
  readonly converged: boolean;
}

/** Minimise f by BFGS. f may return Infinity outside its domain; the line search backs off. */
export function bfgs(f: (x: Float64Array) => number, x0: Float64Array, maxIter = 200, gtol = 1e-4): MinResult {
  const d = x0.length;
  let x = Float64Array.from(x0);
  let fx = f(x);
  if (!Number.isFinite(fx)) return { x, fx, iterations: 0, converged: false };
  let g = gradient(f, x);
  let H = eye(d); // inverse Hessian approximation
  for (let it = 0; it < maxIter; it++) {
    let gnorm = 0;
    for (const v of g) gnorm = Math.max(gnorm, Math.abs(v));
    if (gnorm < gtol) return { x, fx, iterations: it, converged: true };
    const p = new Float64Array(d);
    for (let i = 0; i < d; i++) {
      let s = 0;
      for (let j = 0; j < d; j++) s -= H.d[i * d + j]! * g[j]!;
      p[i] = s;
    }
    let slope = 0;
    for (let i = 0; i < d; i++) slope += g[i]! * p[i]!;
    if (slope >= 0) { // not a descent direction: restart from steepest descent
      H = eye(d);
      for (let i = 0; i < d; i++) p[i] = -g[i]!;
      slope = -g.reduce((s, v) => s + v * v, 0);
    }
    // keep steps sane on the log/logit scale
    let pmax = 0;
    for (const v of p) pmax = Math.max(pmax, Math.abs(v));
    let alpha = pmax > 2 ? 2 / pmax : 1;
    let xn = x, fn = Infinity;
    for (let ls = 0; ls < 40; ls++) {
      xn = x.map((v, i) => v + alpha * p[i]!);
      fn = f(xn);
      if (Number.isFinite(fn) && fn <= fx + 1e-4 * alpha * slope) break;
      alpha *= 0.5;
    }
    if (!(fn < fx)) return { x, fx, iterations: it, converged: gnorm < 1e-2 };
    const gn = gradient(f, xn);
    const s = xn.map((v, i) => v - x[i]!);
    const y = gn.map((v, i) => v - g[i]!);
    let sy = 0;
    for (let i = 0; i < d; i++) sy += s[i]! * y[i]!;
    if (sy > 1e-12) {
      // H ← (I − ρ s yᵀ) H (I − ρ y sᵀ) + ρ s sᵀ
      const rho = 1 / sy;
      const Hy = new Float64Array(d);
      for (let i = 0; i < d; i++) { let t = 0; for (let j = 0; j < d; j++) t += H.d[i * d + j]! * y[j]!; Hy[i] = t; }
      let yHy = 0;
      for (let i = 0; i < d; i++) yHy += y[i]! * Hy[i]!;
      const nH = zeros(d, d);
      for (let i = 0; i < d; i++) {
        for (let j = 0; j < d; j++) {
          nH.d[i * d + j] = H.d[i * d + j]! - rho * (Hy[i]! * s[j]! + s[i]! * Hy[j]!) + (rho * rho * yHy + rho) * s[i]! * s[j]!;
        }
      }
      H = nH;
    }
    x = xn; fx = fn; g = gn;
  }
  return { x, fx, iterations: maxIter, converged: false };
}

/** Central-difference Hessian of f at x. */
export function hessian(f: (x: Float64Array) => number, x: Float64Array, h = 1e-3): Mat {
  const d = x.length;
  const H = zeros(d, d);
  const f0 = f(x);
  const at = (i: number, di: number, j: number, dj: number): number => {
    const y = Float64Array.from(x);
    y[i]! += di; y[j]! += dj;
    return f(y);
  };
  for (let i = 0; i < d; i++) {
    H.d[i * d + i] = (at(i, h, i, 0) - 2 * f0 + at(i, -h, i, 0)) / (h * h);
    for (let j = i + 1; j < d; j++) {
      const v = (at(i, h, j, h) - at(i, h, j, -h) - at(i, -h, j, h) + at(i, -h, j, -h)) / (4 * h * h);
      H.d[i * d + j] = v;
      H.d[j * d + i] = v;
    }
  }
  return H;
}

/**
 * Laplace covariance: inverse of the Hessian of −log p at the mode. If the Hessian is
 * not positive definite (a flat or ridged direction) its eigen-directions are not
 * trusted and a cautious diagonal fallback is used instead.
 */
export function laplaceCovariance(negLogP: (x: Float64Array) => number, mode: Float64Array): { cov: Mat; ok: boolean } {
  const d = mode.length;
  const H = hessian(negLogP, mode);
  if (cholesky(H)) {
    const cov = solve(H, eye(d));
    if (cholesky(cov)) return { cov, ok: true };
  }
  const cov = zeros(d, d);
  for (let i = 0; i < d; i++) {
    const hii = H.d[i * d + i]!;
    cov.d[i * d + i] = hii > 1e-6 ? Math.min(1, 1 / hii) : 0.25;
  }
  return { cov, ok: false };
}
