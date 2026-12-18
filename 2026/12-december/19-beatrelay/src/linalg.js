// Tiny dense linear algebra for the k x k systems in the Gibbs samplers
// (k is 2 or 3 here, but nothing below assumes that).

export function cholesky(A) {
  const n = A.length;
  const L = Array.from({ length: n }, () => new Array(n).fill(0));
  for (let i = 0; i < n; i++) {
    for (let j = 0; j <= i; j++) {
      let s = A[i][j];
      for (let k = 0; k < j; k++) s -= L[i][k] * L[j][k];
      if (i === j) {
        if (!(s > 0)) throw new RangeError('matrix is not positive definite');
        L[i][i] = Math.sqrt(s);
      } else {
        L[i][j] = s / L[j][j];
      }
    }
  }
  return L;
}

// Solve L y = b (forward) then L^T x = y (back).
export function cholSolve(L, b) {
  const n = L.length, y = new Array(n), x = new Array(n);
  for (let i = 0; i < n; i++) {
    let s = b[i];
    for (let k = 0; k < i; k++) s -= L[i][k] * y[k];
    y[i] = s / L[i][i];
  }
  for (let i = n - 1; i >= 0; i--) {
    let s = y[i];
    for (let k = i + 1; k < n; k++) s -= L[k][i] * x[k];
    x[i] = s / L[i][i];
  }
  return x;
}

// Solve L^T x = z: maps iid normals z to a draw with covariance (L L^T)^-1.
export function cholBackSolveT(L, z) {
  const n = L.length, x = new Array(n);
  for (let i = n - 1; i >= 0; i--) {
    let s = z[i];
    for (let k = i + 1; k < n; k++) s -= L[k][i] * x[k];
    x[i] = s / L[i][i];
  }
  return x;
}

export function inverseSpd(A) {
  const n = A.length, L = cholesky(A);
  const inv = Array.from({ length: n }, () => new Array(n).fill(0));
  for (let j = 0; j < n; j++) {
    const e = new Array(n).fill(0); e[j] = 1;
    const col = cholSolve(L, e);
    for (let i = 0; i < n; i++) inv[i][j] = col[i];
  }
  return inv;
}

// Draw from N(Q^-1 b, Q^-1) given a precision matrix Q (Rue 2001).
export function drawGaussianCanonical(Q, b, rng) {
  const L = cholesky(Q);
  const m = cholSolve(L, b);
  const z = m.map(() => rng.normal());
  const e = cholBackSolveT(L, z);
  return m.map((v, i) => v + e[i]);
}

export function dot(a, b) { let s = 0; for (let i = 0; i < a.length; i++) s += a[i] * b[i]; return s; }
