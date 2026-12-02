// Tiny dense linear algebra for the 4x4 problems the fitter solves (arrays of arrays).

/** Cholesky factor L (lower) of a symmetric positive definite matrix, or null. */
export function cholesky(A) {
  const n = A.length;
  const L = Array.from({ length: n }, () => new Array(n).fill(0));
  for (let i = 0; i < n; i++) {
    for (let j = 0; j <= i; j++) {
      let s = A[i][j];
      for (let k = 0; k < j; k++) s -= L[i][k] * L[j][k];
      if (i === j) {
        if (!(s > 0)) return null;
        L[i][i] = Math.sqrt(s);
      } else L[i][j] = s / L[j][j];
    }
  }
  return L;
}

/** Solves A x = b given the Cholesky factor L of A. */
export function cholSolve(L, b) {
  const n = L.length, y = new Array(n), x = new Array(n);
  for (let i = 0; i < n; i++) { let s = b[i]; for (let k = 0; k < i; k++) s -= L[i][k] * y[k]; y[i] = s / L[i][i]; }
  for (let i = n - 1; i >= 0; i--) { let s = y[i]; for (let k = i + 1; k < n; k++) s -= L[k][i] * x[k]; x[i] = s / L[i][i]; }
  return x;
}

/** Inverse of an SPD matrix via Cholesky; adds growing jitter if needed. */
export function spdInverse(A) {
  const n = A.length;
  let jitter = 0, L = cholesky(A);
  const scale = Math.max(...A.map((r, i) => Math.abs(r[i])), 1e-300);
  while (!L) {
    jitter = jitter ? jitter * 10 : 1e-10 * scale;
    if (jitter > scale) throw new Error('matrix is not positive definite');
    L = cholesky(A.map((r, i) => r.map((v, j) => v + (i === j ? jitter : 0))));
  }
  const inv = [];
  for (let j = 0; j < n; j++) { const e = new Array(n).fill(0); e[j] = 1; inv.push(cholSolve(L, e)); }
  return inv.map((_, i) => inv.map((col) => col[i]));
}

/** log determinant from a Cholesky factor. */
export function logDetChol(L) { let s = 0; for (let i = 0; i < L.length; i++) s += Math.log(L[i][i]); return 2 * s; }

export function matVec(A, x) { return A.map((r) => r.reduce((s, v, j) => s + v * x[j], 0)); }
