package montecarlo

import (
	"math"
	"sort"
	"testing"

	"github.com/reihooneh/daily-challenges/creasewing/internal/design"
	"github.com/reihooneh/daily-challenges/creasewing/internal/flight"
	"github.com/reihooneh/daily-challenges/creasewing/internal/vlm"
)

func TestNormInvAgainstErfinv(t *testing.T) {
	for _, p := range []float64{1e-10, 1e-4, 0.01, 0.02425, 0.1, 0.3, 0.5, 0.77, 0.975, 0.999, 1 - 1e-9} {
		want := math.Sqrt2 * math.Erfinv(2*p-1)
		if got := NormInv(p); math.Abs(got-want) > 1e-8*(1+math.Abs(want)) {
			t.Errorf("NormInv(%g) = %.12f, want %.12f", p, got, want)
		}
	}
	if !math.IsInf(NormInv(0), -1) || !math.IsInf(NormInv(1), 1) {
		t.Error("tails")
	}
}

func TestLatinHypercubeIsStratified(t *testing.T) {
	n := 50
	d, err := LatinHypercube(n, 3, false)
	if err != nil {
		t.Fatal(err)
	}
	for dim := 0; dim < 6; dim++ {
		seen := make([]bool, n)
		for _, row := range d {
			u := 0.5 * math.Erfc(-row[dim]/math.Sqrt2)
			k := int(u * float64(n))
			if seen[k] {
				t.Fatalf("dim %d: stratum %d hit twice", dim, k)
			}
			seen[k] = true
		}
	}
	if _, err := LatinHypercube(0, 1, false); err == nil {
		t.Error("zero throws accepted")
	}
	if _, err := LatinHypercube(MaxThrows+1, 1, false); err == nil {
		t.Error("too many throws accepted")
	}
}

func TestSameSeedSameDraws(t *testing.T) {
	a, _ := LatinHypercube(20, 9, false)
	b, _ := LatinHypercube(20, 9, false)
	for i := range a {
		if a[i] != b[i] {
			t.Fatal("draws not reproducible")
		}
	}
}

func TestQuantileAndBootstrap(t *testing.T) {
	x := []float64{1, 2, 3, 4, 5}
	if Quantile(x, 0.5) != 3 || Quantile(x, 0) != 1 || Quantile(x, 1) != 5 || Quantile(x, 0.25) != 2 {
		t.Error("quantiles")
	}
	if !math.IsNaN(Quantile(nil, 0.5)) {
		t.Error("empty quantile")
	}
	var big []float64
	for i := 0; i < 301; i++ {
		big = append(big, float64(i))
	}
	lo, hi := BootstrapMedian(big, 300, 1)
	if !(lo < 150 && hi > 150 && hi-lo < 60) {
		t.Errorf("bootstrap interval [%g, %g]", lo, hi)
	}
}

func model(t *testing.T) (*design.Design, *flight.Model) {
	d, err := design.LoadFile("../../examples/glider.plane")
	if err != nil {
		t.Fatal(err)
	}
	m, err := flight.Build(d, vlm.DefaultOptions)
	if err != nil {
		t.Fatal(err)
	}
	return d, m
}

func TestRunSummary(t *testing.T) {
	d, m := model(t)
	dr, _ := LatinHypercube(120, 4, false)
	l := d.Launch
	s := Run(m, Nominal{l.Speed, l.Angle, l.AoA, l.Height, l.PitchRate}, HumanThrow, dr, 10, 4)
	if s.N != 120 || len(s.Flights) != 10 || len(s.Distances) != 120 {
		t.Fatal("counts")
	}
	if !sort.Float64sAreSorted(s.Distances) || !(s.P10 <= s.Median && s.Median <= s.P90) {
		t.Error("ordering")
	}
	if !(s.MedianLo <= s.Median && s.Median <= s.MedianHi) {
		t.Errorf("median %g outside its CI [%g, %g]", s.Median, s.MedianLo, s.MedianHi)
	}
	if s.DivergedRate > 0 {
		t.Error("simulations diverged")
	}
	// No spread: every throw is the nominal throw.
	z := Run(m, Nominal{l.Speed, l.Angle, l.AoA, l.Height, l.PitchRate}, Spread{}, dr[:5], 0, 1)
	if z.Std > 1e-12 {
		t.Errorf("zero spread gave std %g", z.Std)
	}
}

func TestLatinHypercubeReducesVariance(t *testing.T) {
	d, m := model(t)
	l := d.Launch
	nom := Nominal{l.Speed, l.Angle, l.AoA, l.Height, l.PitchRate}
	varOf := func(plain bool) float64 {
		var means []float64
		for r := 0; r < 30; r++ {
			dr, _ := LatinHypercube(32, uint64(100+r), plain)
			means = append(means, Run(m, nom, HumanThrow, dr, 0, 1).Mean)
		}
		mu, sd := meanStd(means)
		_ = mu
		return sd * sd
	}
	if lhs, plain := varOf(false), varOf(true); lhs >= plain {
		t.Errorf("LHS variance %g not below plain %g", lhs, plain)
	}
}
