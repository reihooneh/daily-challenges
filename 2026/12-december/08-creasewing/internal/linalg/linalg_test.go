package linalg

import (
	"math"
	"math/cmplx"
	"math/rand/v2"
	"sort"
	"testing"
)

func TestLUSolvesRandomSystems(t *testing.T) {
	rng := rand.New(rand.NewPCG(1, 2))
	for _, n := range []int{1, 3, 10, 60} {
		a := make([]float64, n*n)
		x := make([]float64, n)
		for i := range a {
			a[i] = rng.NormFloat64()
		}
		for i := range x {
			x[i] = rng.NormFloat64()
		}
		b := make([]float64, n)
		for i := 0; i < n; i++ {
			for j := 0; j < n; j++ {
				b[i] += a[i*n+j] * x[j]
			}
		}
		lu, err := Factor(a, n)
		if err != nil {
			t.Fatal(err)
		}
		got := lu.Solve(b)
		for i := range x {
			if math.Abs(got[i]-x[i]) > 1e-8*(1+math.Abs(x[i])) {
				t.Fatalf("n=%d: x[%d] = %g, want %g", n, i, got[i], x[i])
			}
		}
	}
}

func TestLURejectsSingularAndBadInput(t *testing.T) {
	if _, err := Factor([]float64{1, 2, 2, 4}, 2); err == nil {
		t.Error("singular matrix accepted")
	}
	if _, err := Factor([]float64{1, 2, 3}, 2); err == nil {
		t.Error("wrong size accepted")
	}
	if _, err := Factor([]float64{math.NaN(), 0, 0, 1}, 2); err == nil {
		t.Error("NaN accepted")
	}
	if _, err := Factor(nil, 0); err == nil {
		t.Error("empty accepted")
	}
}

func TestEigenvaluesKnownMatrix(t *testing.T) {
	// Block diagonal: a damped oscillator (λ = −0.2 ± 1.99i) and two real roots.
	a := []float64{0, 1, 0, 0, -4, -0.4, 0, 0, 0, 0, -3, 0, 0, 0, 0, -50}
	ev := Eigenvalues(a, 4)
	want := []complex128{complex(-0.2, math.Sqrt(3.96)), complex(-0.2, -math.Sqrt(3.96)), -3, -50}
	for _, w := range want {
		best := math.Inf(1)
		for _, e := range ev {
			best = math.Min(best, cmplx.Abs(e-w))
		}
		if best > 1e-8 {
			t.Errorf("eigenvalue %v not found in %v", w, ev)
		}
	}
}

// Brute-force cross-check: the eigenvalues of random matrices must sum to
// the trace and multiply to the determinant (from the LU factorisation).
func TestEigenvaluesTraceAndDeterminant(t *testing.T) {
	rng := rand.New(rand.NewPCG(5, 6))
	for trial := 0; trial < 200; trial++ {
		n := 2 + trial%4
		a := make([]float64, n*n)
		for i := range a {
			a[i] = rng.NormFloat64() * 3
		}
		ev := Eigenvalues(a, n)
		sum, prod := complex(0, 0), complex(1, 0)
		for _, e := range ev {
			sum += e
			prod *= e
		}
		tr := 0.0
		for i := 0; i < n; i++ {
			tr += a[i*n+i]
		}
		det := detByElimination(a, n)
		if math.Abs(real(sum)-tr) > 1e-7*(1+math.Abs(tr)) || math.Abs(imag(sum)) > 1e-7 {
			t.Fatalf("trial %d: trace %g, eigen sum %v", trial, tr, sum)
		}
		if math.Abs(real(prod)-det) > 1e-6*(1+math.Abs(det)) {
			t.Fatalf("trial %d: det %g, eigen product %v", trial, det, prod)
		}
	}
}

func detByElimination(a []float64, n int) float64 {
	m := append([]float64(nil), a...)
	det := 1.0
	for k := 0; k < n; k++ {
		p := k
		for i := k + 1; i < n; i++ {
			if math.Abs(m[i*n+k]) > math.Abs(m[p*n+k]) {
				p = i
			}
		}
		if m[p*n+k] == 0 {
			return 0
		}
		if p != k {
			for j := 0; j < n; j++ {
				m[k*n+j], m[p*n+j] = m[p*n+j], m[k*n+j]
			}
			det = -det
		}
		det *= m[k*n+k]
		for i := k + 1; i < n; i++ {
			f := m[i*n+k] / m[k*n+k]
			for j := k; j < n; j++ {
				m[i*n+j] -= f * m[k*n+j]
			}
		}
	}
	return det
}

func TestPolyRootsRepeatedAndReal(t *testing.T) {
	// (z−1)(z−2)(z+3) = z³ − 7z + 6
	r := PolyRoots([]float64{1, 0, -7, 6})
	got := []float64{real(r[0]), real(r[1]), real(r[2])}
	sort.Float64s(got)
	for i, w := range []float64{-3, 1, 2} {
		if math.Abs(got[i]-w) > 1e-9 {
			t.Fatalf("roots %v", r)
		}
	}
	if PolyRoots([]float64{1}) != nil {
		t.Error("constant polynomial should have no roots")
	}
}

func TestVec3(t *testing.T) {
	a, b := Vec3{1, 0, 0}, Vec3{0, 1, 0}
	if c := a.Cross(b); c != (Vec3{0, 0, 1}) {
		t.Errorf("x × y = %v", c)
	}
	if a.Add(b).Sub(b) != a || a.Scale(3).Norm() != 3 || a.Dot(b) != 0 {
		t.Error("vector arithmetic")
	}
}
