// Package linalg holds the small amount of linear algebra Creasewing needs:
// 3-vectors, a dense LU factorisation with partial pivoting (factor once,
// solve for many right-hand sides) and eigenvalues of small real matrices
// through the characteristic polynomial and Durand–Kerner root finding.
package linalg

import (
	"errors"
	"math"
	"math/cmplx"
)

// Vec3 is a point or direction in body axes (x back, y right, z up).
type Vec3 struct{ X, Y, Z float64 }

func (a Vec3) Add(b Vec3) Vec3      { return Vec3{a.X + b.X, a.Y + b.Y, a.Z + b.Z} }
func (a Vec3) Sub(b Vec3) Vec3      { return Vec3{a.X - b.X, a.Y - b.Y, a.Z - b.Z} }
func (a Vec3) Scale(s float64) Vec3 { return Vec3{a.X * s, a.Y * s, a.Z * s} }
func (a Vec3) Dot(b Vec3) float64   { return a.X*b.X + a.Y*b.Y + a.Z*b.Z }
func (a Vec3) Norm() float64        { return math.Sqrt(a.Dot(a)) }
func (a Vec3) Cross(b Vec3) Vec3 {
	return Vec3{a.Y*b.Z - a.Z*b.Y, a.Z*b.X - a.X*b.Z, a.X*b.Y - a.Y*b.X}
}

// LU is a factorised square matrix P·A = L·U stored in place.
type LU struct {
	n   int
	a   []float64
	piv []int
}

// ErrSingular is returned when a pivot is (numerically) zero.
var ErrSingular = errors.New("linalg: matrix is singular")

// Factor computes the LU factorisation of the n×n row-major matrix a.
// a is copied, so the caller's slice is left untouched.
func Factor(a []float64, n int) (*LU, error) {
	if n <= 0 || len(a) != n*n {
		return nil, errors.New("linalg: bad matrix size")
	}
	m := make([]float64, len(a))
	copy(m, a)
	piv := make([]int, n)
	scale := 0.0
	for _, v := range m {
		scale = math.Max(scale, math.Abs(v))
	}
	if scale == 0 || math.IsNaN(scale) || math.IsInf(scale, 0) {
		return nil, ErrSingular
	}
	for k := 0; k < n; k++ {
		p := k
		best := math.Abs(m[k*n+k])
		for i := k + 1; i < n; i++ {
			if v := math.Abs(m[i*n+k]); v > best {
				best, p = v, i
			}
		}
		if best <= 1e-14*scale {
			return nil, ErrSingular
		}
		piv[k] = p
		if p != k {
			for j := 0; j < n; j++ {
				m[k*n+j], m[p*n+j] = m[p*n+j], m[k*n+j]
			}
		}
		inv := 1 / m[k*n+k]
		for i := k + 1; i < n; i++ {
			f := m[i*n+k] * inv
			if f == 0 {
				continue
			}
			m[i*n+k] = f
			ri, rk := m[i*n:i*n+n], m[k*n:k*n+n]
			for j := k + 1; j < n; j++ {
				ri[j] -= f * rk[j]
			}
		}
	}
	return &LU{n: n, a: m, piv: piv}, nil
}

// Solve returns x with A·x = b.
func (f *LU) Solve(b []float64) []float64 {
	n := f.n
	x := make([]float64, n)
	copy(x, b)
	for k := 0; k < n; k++ {
		if p := f.piv[k]; p != k {
			x[k], x[p] = x[p], x[k]
		}
	}
	for i := 0; i < n; i++ {
		s := x[i]
		for j := 0; j < i; j++ {
			s -= f.a[i*n+j] * x[j]
		}
		x[i] = s
	}
	for i := n - 1; i >= 0; i-- {
		s := x[i]
		for j := i + 1; j < n; j++ {
			s -= f.a[i*n+j] * x[j]
		}
		x[i] = s / f.a[i*n+i]
	}
	return x
}

// CharPoly returns the coefficients c[0..n] of det(λI − A) = Σ c[k] λ^(n−k)
// (c[0] = 1) by the Faddeev–LeVerrier recursion. Fine for n ≤ 8.
func CharPoly(a []float64, n int) []float64 {
	c := make([]float64, n+1)
	c[0] = 1
	m := make([]float64, n*n) // M_0 = 0
	am := make([]float64, n*n)
	for k := 1; k <= n; k++ {
		// M_k = A·M_{k−1} + c_{k−1} I
		for i := 0; i < n; i++ {
			for j := 0; j < n; j++ {
				s := 0.0
				for l := 0; l < n; l++ {
					s += a[i*n+l] * m[l*n+j]
				}
				am[i*n+j] = s
			}
		}
		for i := 0; i < n; i++ {
			am[i*n+i] += c[k-1]
		}
		copy(m, am)
		// c_k = −tr(A·M_k)/k
		tr := 0.0
		for i := 0; i < n; i++ {
			for l := 0; l < n; l++ {
				tr += a[i*n+l] * m[l*n+i]
			}
		}
		c[k] = -tr / float64(k)
	}
	return c
}

// PolyRoots finds all roots of the monic polynomial Σ c[k] z^(n−k)
// with the Durand–Kerner (Weierstrass) simultaneous iteration.
func PolyRoots(c []float64) []complex128 {
	n := len(c) - 1
	if n < 1 {
		return nil
	}
	// Cauchy bound on root size keeps the starting circle sensible.
	r := 0.0
	for _, v := range c[1:] {
		r = math.Max(r, math.Abs(v/c[0]))
	}
	r = 1 + r
	z := make([]complex128, n)
	for i := range z {
		// Points on a circle, rotated off the real axis so conjugate pairs can separate.
		z[i] = cmplx.Rect(r*0.9, 2*math.Pi*float64(i)/float64(n)+0.4)
	}
	eval := func(x complex128) complex128 {
		p := complex(c[0], 0)
		for _, v := range c[1:] {
			p = p*x + complex(v, 0)
		}
		return p
	}
	for it := 0; it < 500; it++ {
		maxStep := 0.0
		for i := range z {
			den := complex(c[0], 0)
			for j := range z {
				if j != i {
					d := z[i] - z[j]
					if d == 0 {
						d = complex(1e-12, 1e-12)
					}
					den *= d
				}
			}
			step := eval(z[i]) / den
			z[i] -= step
			maxStep = math.Max(maxStep, cmplx.Abs(step)/(1+cmplx.Abs(z[i])))
		}
		if maxStep < 1e-14 {
			break
		}
	}
	// Polish with Newton and snap near-real roots onto the axis.
	for i := range z {
		for k := 0; k < 3; k++ {
			p, dp := complex(c[0], 0), complex(0, 0)
			for _, v := range c[1:] {
				dp = dp*z[i] + p
				p = p*z[i] + complex(v, 0)
			}
			if dp != 0 {
				z[i] -= p / dp
			}
		}
		if math.Abs(imag(z[i])) < 1e-9*(1+math.Abs(real(z[i]))) {
			z[i] = complex(real(z[i]), 0)
		}
	}
	return z
}

// Eigenvalues of a small real n×n matrix.
func Eigenvalues(a []float64, n int) []complex128 {
	return PolyRoots(CharPoly(a, n))
}
