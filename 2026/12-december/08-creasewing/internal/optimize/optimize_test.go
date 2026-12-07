package optimize

import (
	"math"
	"testing"

	"github.com/reihooneh/daily-challenges/creasewing/internal/design"
	"github.com/reihooneh/daily-challenges/creasewing/internal/montecarlo"
	"github.com/reihooneh/daily-challenges/creasewing/internal/vlm"
)

func TestNelderMeadRosenbrock(t *testing.T) {
	// Rosenbrock mapped into the unit box: minimum at u = (0.75, 0.75).
	f := func(u []float64) float64 {
		x, y := 4*u[0]-2, 4*u[1]-2
		return (1-x)*(1-x) + 100*(y-x*x)*(y-x*x)
	}
	x, fx := NelderMead(f, []float64{0.2, 0.8}, 3000, 0.1)
	if fx > 1e-6 || math.Abs(x[0]-0.75) > 1e-3 || math.Abs(x[1]-0.75) > 1e-3 {
		t.Errorf("Rosenbrock: %v f=%g", x, fx)
	}
}

func TestNelderMeadStaysInTheBox(t *testing.T) {
	f := func(u []float64) float64 {
		for _, v := range u {
			if v < 0 || v > 1 {
				panic("left the box")
			}
		}
		return u[0] + u[1] + u[2] // minimum on the corner
	}
	x, _ := NelderMead(f, []float64{0.9, 0.9, 0.9}, 500, 0.3)
	for _, v := range x {
		if v > 1e-3 {
			t.Errorf("corner not reached: %v", x)
		}
	}
}

func objective(t *testing.T) (*design.Design, *Objective) {
	d, err := design.LoadFile("../../examples/glider.plane")
	if err != nil {
		t.Fatal(err)
	}
	dr, _ := montecarlo.LatinHypercube(16, 2, false)
	return d, &Objective{Goal: "distance", Kappa: 0.5, MinSM: 0.03, Spread: montecarlo.HumanThrow, Draws: dr, Mesh: vlm.Options{Spanwise: 8, Chordwise: 4}}
}

// Brute force: on the first two knobs (clip position and mass) the simplex
// must do at least as well as an exhaustive 13×13 grid.
func TestSimplexBeatsGrid(t *testing.T) {
	d, o := objective(t)
	_, gridBest, err := Grid(d, o, 2, 13)
	if err != nil {
		t.Fatal(err)
	}
	vars, base := Vars(d)
	f := func(u []float64) float64 {
		dd := base.Clone()
		for i := 0; i < 2; i++ {
			vars[i].Set(dd, vars[i].Lo+u[i]*(vars[i].Hi-vars[i].Lo))
		}
		return -o.Score(dd).Score
	}
	best := math.Inf(1)
	for _, start := range [][]float64{{0.2, 0.2}, {0.5, 0.5}, {0.8, 0.3}} {
		_, fx := NelderMead(f, start, 120, 0.15)
		best = math.Min(best, fx)
	}
	if -best < gridBest.Score-0.05 {
		t.Errorf("simplex %.3f worse than grid %.3f", -best, gridBest.Score)
	}
}

func TestTuneImprovesAndKeepsMargin(t *testing.T) {
	d, o := objective(t)
	res, err := Tune(d, o, 2, 120, 1)
	if err != nil {
		t.Fatal(err)
	}
	if res.After.Score < res.Before.Score {
		t.Errorf("tuning made it worse: %g → %g", res.Before.Score, res.After.Score)
	}
	if res.After.SM < o.MinSM-0.01 {
		t.Errorf("tuned design has margin %.3f", res.After.SM)
	}
	for i, v := range res.Vars {
		if res.Best[i] < v.Lo-1e-9 || res.Best[i] > v.Hi+1e-9 {
			t.Errorf("%s = %g outside [%g, %g]", v.Name, res.Best[i], v.Lo, v.Hi)
		}
	}
	if err := res.Design.Validate(); err != nil {
		t.Error(err)
	}
}

func TestBudgetsAreBounded(t *testing.T) {
	d, o := objective(t)
	if _, err := Tune(d, o, 1, MaxEvaluations+1, 1); err == nil {
		t.Error("huge budget accepted")
	}
	if _, err := Tune(d, o, 0, 100, 1); err == nil {
		t.Error("zero starts accepted")
	}
	if _, _, err := Grid(d, o, 4, 40); err == nil {
		t.Error("huge grid accepted")
	}
}

func TestVarsDoNotTouchTheOriginal(t *testing.T) {
	d, _ := objective(t)
	n := len(d.Masses)
	vars, c := Vars(d)
	vars[0].Set(c, 99)
	if len(d.Masses) != n {
		t.Error("original design modified")
	}
}
