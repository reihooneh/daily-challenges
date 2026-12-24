package search

import (
	"math"
	"math/rand/v2"
	"strings"
	"testing"

	"github.com/reihooneh/daily-challenges/seekfold/internal/motion"
	"github.com/reihooneh/daily-challenges/seekfold/internal/scenario"
	"github.com/reihooneh/daily-challenges/seekfold/internal/terrain"
)

func obj(G, r, e []float64) float64 {
	s := 0.0
	for i := range G {
		s += G[i] * math.Exp(-r[i]*e[i])
	}
	return s
}

// Two segments with equal rates: e1 - e2 = ln(G1/G2)/r when both are used.
func TestStoneClosedForm(t *testing.T) {
	G := []float64{0.6, 0.3}
	r := []float64{0.5, 0.5}
	e := Stone(G, r, 4, 0)
	want1 := (4 + math.Log(2)/0.5) / 2
	if math.Abs(e[0]-want1) > 1e-9 || math.Abs(e[0]+e[1]-4) > 1e-9 {
		t.Fatalf("got %v, want e1 = %v", e, want1)
	}
	// Small budget: everything goes to the best segment.
	e = Stone(G, r, 0.5, 0)
	if e[1] != 0 || math.Abs(e[0]-0.5) > 1e-9 {
		t.Fatalf("small budget %v", e)
	}
}

// Stone against an exhaustive search over a fine simplex grid.
func TestStoneMatchesBruteForce(t *testing.T) {
	rng := rand.New(rand.NewPCG(9, 9))
	for trial := 0; trial < 200; trial++ {
		G := []float64{rng.Float64(), rng.Float64(), rng.Float64()}
		r := []float64{0.1 + rng.Float64(), 0.1 + rng.Float64(), 0.1 + rng.Float64()}
		E := 0.5 + 6*rng.Float64()
		capE := 0.0
		if trial%3 == 0 {
			capE = E * (0.34 + 0.5*rng.Float64())
		}
		e := Stone(G, r, E, capE)
		sum := 0.0
		for _, v := range e {
			sum += v
			if v < -1e-12 || (capE > 0 && v > capE+1e-9) {
				t.Fatalf("infeasible %v", e)
			}
		}
		if math.Abs(sum-E) > 1e-7 {
			t.Fatalf("budget %v != %v", sum, E)
		}
		best := math.Inf(1)
		const N = 300
		for i := 0; i <= N; i++ {
			for j := 0; i+j <= N; j++ {
				x := []float64{E * float64(i) / N, E * float64(j) / N, E * float64(N-i-j) / N}
				if capE > 0 && (x[0] > capE || x[1] > capE || x[2] > capE) {
					continue
				}
				best = math.Min(best, obj(G, r, x))
			}
		}
		if got := obj(G, r, e); got > best+1e-12 {
			t.Fatalf("trial %d: Stone %v worse than grid %v", trial, got, best)
		}
	}
}

func TestStoneEdgeCases(t *testing.T) {
	if e := Stone([]float64{0, 0}, []float64{1, 1}, 5, 0); e[0] != 0 || e[1] != 0 {
		t.Fatal("effort placed where there is no probability")
	}
	if e := Stone([]float64{1, 1}, []float64{1, 1}, 10, 2); e[0] != 2 || e[1] != 2 {
		t.Fatalf("caps below budget: %v", e)
	}
	if e := Stone([]float64{1e-300, 1}, []float64{1, 1e-9}, 3, 0); math.IsNaN(e[0]) || math.IsNaN(e[1]) {
		t.Fatal("NaN on extreme input")
	}
}

// tiny is a 6 x 3 map split into two segments, with walkers and stayers.
func tiny() (*motion.Model, *motion.State, Spec) {
	s := &scenario.Scenario{CellSize: 100, HoursSinceLastSeen: 0.5,
		IPP: scenario.IPP{X: 1, Y: 1},
		Profile: scenario.Profile{Strategies: map[string]float64{"outward": 1, "stay": 1}, SpeedKmh: 1.2,
			StopShape: 1, StopScaleHours: 3},
		Plan: scenario.Plan{Periods: 2, PeriodHours: 0.5, Effort: []float64{2, 2}, SearcherSpeedKmh: 1,
			SweepWidth: map[string]float64{"open": 60, "forest": 20, "scrub": 10, "track": 60}}}
	for y := 0; y < 3; y++ {
		s.Elevation = append(s.Elevation, make([]float64, 6))
		s.Landcover = append(s.Landcover, strings.Repeat(".", 6))
		s.Segments = append(s.Segments, "AAABBB")
	}
	if err := s.Validate(); err != nil {
		panic(err)
	}
	g := terrain.FromScenario(s)
	m := motion.New(s, g)
	rates := g.SegmentRates(s.Plan.SweepWidth, s.Plan.SearcherSpeedKmh)
	st, _ := m.Replay(s, rates)
	st.Normalize()
	return m, st, Spec{Periods: 2, PeriodHours: 0.5, Budget: []float64{2, 2}, Rate: rates, GapTol: 1e-9, Tol: 1e-12, MaxIter: 200}
}

// FAB against an exhaustive search of every split of both periods' budgets.
func TestFABMatchesBruteForce(t *testing.T) {
	m, st, spec := tiny()
	res, err := FAB(m, st, spec)
	if err != nil {
		t.Fatal(err)
	}
	fabMiss := 1 - res.CumPOS[1]
	best := math.Inf(1)
	const N = 80
	for i := 0; i <= N; i++ {
		for j := 0; j <= N; j++ {
			a, b := 2*float64(i)/N, 2*float64(j)/N
			cum, _ := Evaluate(m, st, spec, [][]float64{{a, 2 - a}, {b, 2 - b}})
			best = math.Min(best, 1-cum[1])
		}
	}
	if fabMiss > best+1e-9 {
		t.Fatalf("FAB miss %v worse than grid %v", fabMiss, best)
	}
	if best-fabMiss > 1e-3 {
		t.Fatalf("grid %v much worse than FAB %v: brute force too coarse?", best, fabMiss)
	}
	// The certificate must hold against the brute-force optimum.
	if fabMiss-best > res.Gap+1e-12 {
		t.Fatalf("gap %v does not cover %v", res.Gap, fabMiss-best)
	}
}

func TestFABMonotoneAndBeatsBaselines(t *testing.T) {
	m, st, spec := tiny()
	spec.Budget = []float64{3, 1}
	res, err := FAB(m, st, spec)
	if err != nil {
		t.Fatal(err)
	}
	for i := 1; i < len(res.History); i++ {
		if res.History[i] > res.History[i-1]+1e-15 {
			t.Fatalf("miss probability rose: %v", res.History)
		}
	}
	fin := res.CumPOS[1]
	for _, b := range []*Result{Myopic(m, st, spec), Static(m, st, spec), Uniform(m, st, spec)} {
		if b.CumPOS[1] > fin+1e-12 {
			t.Fatalf("baseline %v beat FAB %v", b.CumPOS[1], fin)
		}
	}
	for tt, e := range res.Effort {
		s := 0.0
		for _, v := range e {
			s += v
		}
		if math.Abs(s-spec.Budget[tt]) > 1e-7 {
			t.Fatalf("period %d uses %v of %v", tt, s, spec.Budget[tt])
		}
	}
}

func TestFWGapZeroAtOptimum(t *testing.T) {
	G := []float64{0.5, 0.2, 0.1}
	r := []float64{0.4, 0.7, 0.3}
	e := Stone(G, r, 5, 0)
	if g := FWGap(G, r, e, 5, 0); g > 1e-9 {
		t.Fatalf("gap at the optimum %v", g)
	}
	if g := FWGap(G, r, []float64{0, 0, 5}, 5, 0); g <= 0 {
		t.Fatal("gap of a bad plan should be positive")
	}
}

func BenchmarkFAB(b *testing.B) {
	m, st, spec := tiny()
	for i := 0; i < b.N; i++ {
		if _, err := FAB(m, st, spec); err != nil {
			b.Fatal(err)
		}
	}
}
