// Small dense linear algebra: just enough for a home with up to a dozen rooms.
// Matrices are row-major Float64Arrays wrapped with their shape.

export interface Mat {
  readonly r: number;
  readonly c: number;
  readonly d: Float64Array;
}

export function zeros(r: number, c: number): Mat {
  return { r, c, d: new Float64Array(r * c) };
}

export function eye(n: number): Mat {
  const m = zeros(n, n);
  for (let i = 0; i < n; i++) m.d[i * n + i] = 1;
  return m;
}

export function fromRows(rows: readonly (readonly number[])[]): Mat {
  const r = rows.length;
  const c = r === 0 ? 0 : rows[0]!.length;
  const m = zeros(r, c);
  for (let i = 0; i < r; i++) {
    const row = rows[i]!;
    if (row.length !== c) throw new Error("ragged matrix");
    for (let j = 0; j < c; j++) m.d[i * c + j] = row[j]!;
  }
  return m;
}

export function get(m: Mat, i: number, j: number): number {
  return m.d[i * m.c + j]!;
}

export function set(m: Mat, i: number, j: number, v: number): void {
  m.d[i * m.c + j] = v;
}

export function clone(m: Mat): Mat {
  return { r: m.r, c: m.c, d: new Float64Array(m.d) };
}

export function mul(a: Mat, b: Mat): Mat {
  if (a.c !== b.r) throw new Error(`shape mismatch ${a.r}x${a.c} * ${b.r}x${b.c}`);
  const out = zeros(a.r, b.c);
  const ad = a.d, bd = b.d, od = out.d;
  for (let i = 0; i < a.r; i++) {
    for (let k = 0; k < a.c; k++) {
      const aik = ad[i * a.c + k]!;
      if (aik === 0) continue;
      const bo = k * b.c, oo = i * b.c;
      for (let j = 0; j < b.c; j++) od[oo + j]! += aik * bd[bo + j]!;
    }
  }
  return out;
}

export function add(a: Mat, b: Mat, scaleB = 1): Mat {
  if (a.r !== b.r || a.c !== b.c) throw new Error("shape mismatch in add");
  const out = zeros(a.r, a.c);
  for (let i = 0; i < a.d.length; i++) out.d[i] = a.d[i]! + scaleB * b.d[i]!;
  return out;
}

export function scale(a: Mat, s: number): Mat {
  const out = zeros(a.r, a.c);
  for (let i = 0; i < a.d.length; i++) out.d[i] = a.d[i]! * s;
  return out;
}

export function transpose(a: Mat): Mat {
  const out = zeros(a.c, a.r);
  for (let i = 0; i < a.r; i++) for (let j = 0; j < a.c; j++) out.d[j * a.r + i] = a.d[i * a.c + j]!;
  return out;
}

/** Induced 1-norm (largest absolute column sum). */
export function norm1(a: Mat): number {
  let best = 0;
  for (let j = 0; j < a.c; j++) {
    let s = 0;
    for (let i = 0; i < a.r; i++) s += Math.abs(a.d[i * a.c + j]!);
    if (s > best) best = s;
  }
  return best;
}

export function matVec(a: Mat, x: ArrayLike<number>): Float64Array {
  const out = new Float64Array(a.r);
  for (let i = 0; i < a.r; i++) {
    let s = 0;
    const o = i * a.c;
    for (let j = 0; j < a.c; j++) s += a.d[o + j]! * x[j]!;
    out[i] = s;
  }
  return out;
}

/** LU factorisation with partial pivoting (Golub & Van Loan, Alg. 3.4.1). */
export interface LU {
  readonly lu: Mat;
  readonly piv: Int32Array;
  readonly singular: boolean;
}

export function luFactor(a: Mat): LU {
  if (a.r !== a.c) throw new Error("LU needs a square matrix");
  const n = a.r;
  const m = clone(a);
  const piv = new Int32Array(n);
  let singular = false;
  for (let i = 0; i < n; i++) piv[i] = i;
  for (let k = 0; k < n; k++) {
    let p = k;
    let best = Math.abs(m.d[k * n + k]!);
    for (let i = k + 1; i < n; i++) {
      const v = Math.abs(m.d[i * n + k]!);
      if (v > best) { best = v; p = i; }
    }
    if (best === 0) { singular = true; continue; }
    if (p !== k) {
      for (let j = 0; j < n; j++) {
        const t = m.d[k * n + j]!;
        m.d[k * n + j] = m.d[p * n + j]!;
        m.d[p * n + j] = t;
      }
      const t = piv[k]!; piv[k] = piv[p]!; piv[p] = t;
    }
    const pivot = m.d[k * n + k]!;
    for (let i = k + 1; i < n; i++) {
      const f = (m.d[i * n + k]! /= pivot);
      if (f === 0) continue;
      for (let j = k + 1; j < n; j++) m.d[i * n + j]! -= f * m.d[k * n + j]!;
    }
  }
  return { lu: m, piv, singular };
}

/** Solve A X = B for X given the LU factors of A. */
export function luSolve(f: LU, b: Mat): Mat {
  if (f.singular) throw new Error("matrix is singular");
  const n = f.lu.r;
  if (b.r !== n) throw new Error("shape mismatch in solve");
  const x = zeros(n, b.c);
  const L = f.lu.d;
  for (let col = 0; col < b.c; col++) {
    const y = new Float64Array(n);
    for (let i = 0; i < n; i++) {
      let s = b.d[f.piv[i]! * b.c + col]!;
      for (let j = 0; j < i; j++) s -= L[i * n + j]! * y[j]!;
      y[i] = s;
    }
    for (let i = n - 1; i >= 0; i--) {
      let s = y[i]!;
      for (let j = i + 1; j < n; j++) s -= L[i * n + j]! * x.d[j * b.c + col]!;
      x.d[i * b.c + col] = s / L[i * n + i]!;
    }
  }
  return x;
}

export function solve(a: Mat, b: Mat): Mat {
  return luSolve(luFactor(a), b);
}

// Padé(13) coefficients from Higham (2005), "The scaling and squaring method
// for the matrix exponential revisited", SIAM J. Matrix Anal. Appl. 26(4).
const PADE13 = [
  64764752532480000, 32382376266240000, 7771770303897600, 1187353796428800,
  129060195264000, 10559470521600, 670442572800, 33522128640, 1323241920,
  40840800, 960960, 16380, 182, 1,
];
const THETA13 = 5.371920351148152;

/** Matrix exponential by scaling and squaring with a [13/13] Padé approximant. */
export function expm(a: Mat): Mat {
  if (a.r !== a.c) throw new Error("expm needs a square matrix");
  const n = a.r;
  for (const v of a.d) if (!Number.isFinite(v)) throw new Error("expm of non-finite matrix");
  const nrm = norm1(a);
  const s = nrm > THETA13 ? Math.max(0, Math.ceil(Math.log2(nrm / THETA13))) : 0;
  const A = scale(a, 1 / 2 ** s);
  const I = eye(n);
  const A2 = mul(A, A), A4 = mul(A2, A2), A6 = mul(A4, A2);
  const b = PADE13;
  const lin = (c6: number, c4: number, c2: number, c0: number): Mat => {
    const out = zeros(n, n);
    for (let i = 0; i < n * n; i++) {
      out.d[i] = c6 * A6.d[i]! + c4 * A4.d[i]! + c2 * A2.d[i]! + c0 * I.d[i]!;
    }
    return out;
  };
  const U = mul(A, add(mul(A6, lin(b[13]!, b[11]!, b[9]!, 0)), lin(b[7]!, b[5]!, b[3]!, b[1]!)));
  const V = add(mul(A6, lin(b[12]!, b[10]!, b[8]!, 0)), lin(b[6]!, b[4]!, b[2]!, b[0]!));
  let R = solve(add(V, U, -1), add(V, U));
  for (let k = 0; k < s; k++) R = mul(R, R);
  return R;
}

/** Cholesky factor L (lower) of a symmetric positive-definite matrix; null if not SPD. */
export function cholesky(a: Mat): Mat | null {
  const n = a.r;
  const L = zeros(n, n);
  for (let i = 0; i < n; i++) {
    for (let j = 0; j <= i; j++) {
      let s = a.d[i * n + j]!;
      for (let k = 0; k < j; k++) s -= L.d[i * n + k]! * L.d[j * n + k]!;
      if (i === j) {
        if (!(s > 0)) return null;
        L.d[i * n + i] = Math.sqrt(s);
      } else {
        L.d[i * n + j] = s / L.d[j * n + j]!;
      }
    }
  }
  return L;
}

/** Symmetrise in place: A <- (A + Aᵀ)/2, guarding covariance matrices against drift. */
export function symmetrize(a: Mat): void {
  const n = a.r;
  for (let i = 0; i < n; i++) {
    for (let j = i + 1; j < n; j++) {
      const v = 0.5 * (a.d[i * n + j]! + a.d[j * n + i]!);
      a.d[i * n + j] = v;
      a.d[j * n + i] = v;
    }
  }
}

/** Copy a sub-block [r0, r0+rows) x [c0, c0+cols). */
export function block(a: Mat, r0: number, c0: number, rows: number, cols: number): Mat {
  const out = zeros(rows, cols);
  for (let i = 0; i < rows; i++) for (let j = 0; j < cols; j++) out.d[i * cols + j] = a.d[(r0 + i) * a.c + c0 + j]!;
  return out;
}
