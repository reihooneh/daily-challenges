package analysis

import (
	"math"
	"testing"
)

func TestMapScore(t *testing.T) {
	pass := []bool{true, true, true, true, false}
	flat := []float64{0.25, 0.25, 0.25, 0.25, 0}
	if MapScore(flat, pass, 2) != 0 {
		t.Fatal("flat map should score 0")
	}
	p := []float64{0.1, 0.2, 0.6, 0.1, 0.9}
	if MapScore(p, pass, 2) != 1 {
		t.Fatal("best cell should score 1 (impassable cells ignored)")
	}
	if got := MapScore([]float64{0.1, 0.2, 0.3, 0.4, 0}, pass, 0); got != -1 {
		t.Fatalf("worst cell scored %v", got)
	}
}

func TestHPDIsSmallestRegion(t *testing.T) {
	p := []float64{0.05, 0.4, 0.1, 0.3, 0.15}
	mask, n := HPD(p, 0.65)
	if n != 2 || !mask[1] || !mask[3] {
		t.Fatalf("got %v %d", mask, n)
	}
	_, n = HPD(p, 0.71)
	if n != 3 {
		t.Fatalf("71%% region has %d cells", n)
	}
}

func TestWilson(t *testing.T) {
	lo, hi := Wilson(5, 10)
	if math.Abs(lo-0.2366) > 1e-4 || math.Abs(hi-0.7634) > 1e-4 {
		t.Fatalf("%v %v", lo, hi)
	}
}

func TestQuantiles(t *testing.T) {
	q := Quantiles([]float64{4, 1, 3, 2, 5}, 0, 0.5, 1, 0.25)
	if q[0] != 1 || q[1] != 3 || q[2] != 5 || q[3] != 2 {
		t.Fatal(q)
	}
}

func TestTemperKeepsRanksAndMass(t *testing.T) {
	p := []float64{0.5, 0.3, 0.15, 0.05, 0}
	q := Temper(p, 0.5)
	s := 0.0
	for i := range q {
		s += q[i]
		if i > 0 && q[i] > q[i-1] {
			t.Fatal("ranks changed")
		}
	}
	if math.Abs(s-1) > 1e-12 || q[0] >= p[0] || q[4] != 0 {
		t.Fatalf("tempered %v", q)
	}
	pass := []bool{true, true, true, true, true}
	if MapScore(p, pass, 2) != MapScore(q, pass, 2) {
		t.Fatal("MapScore should not change")
	}
}

func TestFitTemperRecoversFlatter(t *testing.T) {
	// Truth always in the 3rd-ranked cell: a raw map is overconfident.
	var maps [][]float64
	var truth []int
	for k := 0; k < 20; k++ {
		maps = append(maps, []float64{0.6, 0.2, 0.1, 0.06, 0.04})
		truth = append(truth, 2+k%2)
	}
	tau, _, c90 := FitTemper(maps, truth, []float64{1, 0.8, 0.6, 0.4, 0.2})
	if tau >= 1 || c90 < 0.5 {
		t.Fatalf("tau %v c90 %v", tau, c90)
	}
}
