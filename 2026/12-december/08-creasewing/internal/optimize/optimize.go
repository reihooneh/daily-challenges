// Package optimize tunes a design for robust flights: the clip position,
// clip mass, elevator bend and launch angle that give the best distance
// (or time aloft) averaged over many imperfect throws, minus a penalty on
// their spread. It uses Nelder–Mead simplex search (Nelder & Mead 1965,
// with the adaptive coefficients of Gao & Han 2012) from several starts,
// in a unit box, on common random numbers so the noisy objective is smooth.
package optimize

import (
	"errors"
	"fmt"
	"math"
	"math/rand/v2"
	"sort"

	"github.com/reihooneh/daily-challenges/creasewing/internal/design"
	"github.com/reihooneh/daily-challenges/creasewing/internal/flight"
	"github.com/reihooneh/daily-challenges/creasewing/internal/montecarlo"
	"github.com/reihooneh/daily-challenges/creasewing/internal/vlm"
)

// Var is one tunable knob.
type Var struct {
	Name   string
	Unit   string
	Lo, Hi float64
	Get    func(*design.Design) float64
	Set    func(*design.Design, float64)
}

// Vars lists the knobs a paper aeroplane maker can actually turn. If the
// design has no ballast, a "tuning clip" of zero grams is added at the nose.
func Vars(d *design.Design) ([]Var, *design.Design) {
	d = d.Clone()
	if len(d.Masses) == 0 || d.Masses[len(d.Masses)-1].Name != "tuning_clip" {
		d.Masses = append(d.Masses, design.PointMass{Name: "tuning_clip", Grams: 0, X: 20})
	}
	last := func(d *design.Design) *design.PointMass { return &d.Masses[len(d.Masses)-1] }
	main := d.Surfaces[0]
	tail := math.Max(main.RootLE+main.RootChord, main.TipLE+main.TipChord)
	return []Var{
		{"clip position", "mm", 0, 0.6 * tail,
			func(d *design.Design) float64 { return last(d).X },
			func(d *design.Design, v float64) { last(d).X = v }},
		{"clip mass", "g", 0, 2,
			func(d *design.Design) float64 { return last(d).Grams },
			func(d *design.Design, v float64) { last(d).Grams = v }},
		{"elevator bend", "°", -5, 15,
			func(d *design.Design) float64 { return d.Elevator },
			func(d *design.Design, v float64) { d.Elevator = v }},
		{"launch angle", "°", -10, 30,
			func(d *design.Design) float64 { return d.Launch.Angle },
			func(d *design.Design, v float64) { d.Launch.Angle = v }},
	}, d
}

// Objective scores a design over a fixed batch of throws.
type Objective struct {
	Goal   string  // "distance" or "time"
	Kappa  float64 // risk aversion: score = mean − κ·std
	MinSM  float64 // smallest acceptable static margin
	Spread montecarlo.Spread
	Draws  montecarlo.Draws
	Mesh   vlm.Options
}

// Eval is one scored design.
type Eval struct {
	Score, Mean, Std, SM float64
	Trimmed              bool
}

// Score flies d over the objective's draws.
func (o *Objective) Score(d *design.Design) Eval {
	if err := d.Validate(); err != nil {
		return Eval{Score: -1e3}
	}
	m, err := flight.Build(d, o.Mesh)
	if err != nil {
		return Eval{Score: -1e3}
	}
	ev := Eval{SM: m.SM}
	_, terr := m.FindTrim()
	ev.Trimmed = terr == nil
	l := d.Launch
	s := montecarlo.Run(m, montecarlo.Nominal{Speed: l.Speed, Angle: l.Angle, AoA: l.AoA, Height: l.Height, PitchRate: l.PitchRate}, o.Spread, o.Draws, 0, 1)
	vals := s.Distances
	if o.Goal == "time" {
		vals = s.Times
	}
	ev.Mean, ev.Std = mean(vals), std(vals)
	ev.Score = ev.Mean - o.Kappa*ev.Std
	// A plane with too little static margin flies only on a perfect throw;
	// penalise smoothly so the simplex can still slide back.
	if ev.SM < o.MinSM {
		ev.Score -= 300 * (o.MinSM - ev.SM)
	}
	if !ev.Trimmed {
		ev.Score -= 1
	}
	return ev
}

// Step is one improvement found during the search.
type Step struct {
	Eval  int
	Score float64
}

// Result of a tuning run.
type Result struct {
	Vars          []Var
	Start, Best   []float64 // in physical units
	Before, After Eval
	Design        *design.Design
	Evaluations   int
	History       []Step
}

// MaxEvaluations bounds a tuning run.
const MaxEvaluations = 5000

// Tune searches the knobs with multi-start Nelder–Mead.
func Tune(d0 *design.Design, o *Objective, starts, maxEval int, seed uint64) (*Result, error) {
	if maxEval < 10 || maxEval > MaxEvaluations {
		return nil, fmt.Errorf("optimize: evaluation budget must be 10..%d", MaxEvaluations)
	}
	if starts < 1 || starts > 16 {
		return nil, errors.New("optimize: starts must be 1..16")
	}
	vars, base := Vars(d0)
	res := &Result{Vars: vars}
	toUnit := func(d *design.Design) []float64 {
		u := make([]float64, len(vars))
		for i, v := range vars {
			u[i] = clamp01((v.Get(d) - v.Lo) / (v.Hi - v.Lo))
		}
		return u
	}
	apply := func(u []float64) *design.Design {
		d := base.Clone()
		for i, v := range vars {
			v.Set(d, v.Lo+clamp01(u[i])*(v.Hi-v.Lo))
		}
		return d
	}
	bestScore := math.Inf(-1)
	var bestU []float64
	f := func(u []float64) float64 {
		res.Evaluations++
		e := o.Score(apply(u))
		if e.Score > bestScore {
			bestScore = e.Score
			bestU = append([]float64(nil), u...)
			res.History = append(res.History, Step{res.Evaluations, e.Score})
		}
		return -e.Score
	}
	u0 := toUnit(base)
	res.Start = fromUnit(vars, u0)
	res.Before = o.Score(apply(u0))
	rng := rand.New(rand.NewPCG(seed, 99))
	per := maxEval / starts
	for s := 0; s < starts; s++ {
		start := u0
		if s > 0 {
			start = make([]float64, len(vars))
			for i := range start {
				start[i] = rng.Float64()
			}
		}
		NelderMead(f, start, per, 0.15)
	}
	res.Best = fromUnit(vars, bestU)
	res.Design = apply(bestU)
	res.After = o.Score(res.Design)
	return res, nil
}

func fromUnit(vars []Var, u []float64) []float64 {
	x := make([]float64, len(u))
	for i, v := range vars {
		x[i] = v.Lo + clamp01(u[i])*(v.Hi-v.Lo)
	}
	return x
}

// NelderMead minimises f over the unit box from x0, with an initial
// simplex of edge `step`. Points outside the box are clamped onto it.
func NelderMead(f func([]float64) float64, x0 []float64, maxEval int, step float64) ([]float64, float64) {
	n := len(x0)
	nf := float64(n)
	// Adaptive coefficients (Gao & Han 2012) behave better as n grows.
	alpha, gamma, rho, sigma := 1.0, 1+2/nf, 0.75-1/(2*nf), 1-1/nf
	type pt struct {
		x []float64
		f float64
	}
	evals := 0
	eval := func(x []float64) pt {
		for i := range x {
			x[i] = clamp01(x[i])
		}
		evals++
		return pt{x, f(x)}
	}
	simplex := []pt{eval(append([]float64(nil), x0...))}
	for i := 0; i < n; i++ {
		x := append([]float64(nil), x0...)
		if x[i]+step <= 1 {
			x[i] += step
		} else {
			x[i] -= step
		}
		simplex = append(simplex, eval(x))
	}
	for evals < maxEval {
		sort.Slice(simplex, func(a, b int) bool { return simplex[a].f < simplex[b].f })
		if simplex[n].f-simplex[0].f < 1e-6 && spread(simplex[0].x, simplex[n].x) < 1e-4 {
			break
		}
		cen := make([]float64, n)
		for _, p := range simplex[:n] {
			for i := range cen {
				cen[i] += p.x[i] / nf
			}
		}
		along := func(t float64) []float64 {
			x := make([]float64, n)
			for i := range x {
				x[i] = cen[i] + t*(simplex[n].x[i]-cen[i])
			}
			return x
		}
		r := eval(along(-alpha))
		switch {
		case r.f < simplex[0].f:
			if e := eval(along(-alpha * gamma)); e.f < r.f {
				simplex[n] = e
			} else {
				simplex[n] = r
			}
		case r.f < simplex[n-1].f:
			simplex[n] = r
		default:
			t := rho
			if r.f < simplex[n].f {
				t = -rho * alpha // outside contraction
			}
			if c := eval(along(t)); c.f < math.Min(r.f, simplex[n].f) {
				simplex[n] = c
			} else {
				for k := 1; k <= n; k++ {
					x := make([]float64, n)
					for i := range x {
						x[i] = simplex[0].x[i] + sigma*(simplex[k].x[i]-simplex[0].x[i])
					}
					simplex[k] = eval(x)
				}
			}
		}
	}
	sort.Slice(simplex, func(a, b int) bool { return simplex[a].f < simplex[b].f })
	return simplex[0].x, simplex[0].f
}

// Grid is the brute-force reference: every combination of `steps` values
// of the first `dims` knobs, the others left at the design's values.
func Grid(d0 *design.Design, o *Objective, dims, steps int) ([]float64, Eval, error) {
	if steps < 2 || steps > 40 || dims < 1 || dims > 4 || math.Pow(float64(steps), float64(dims)) > 4000 {
		return nil, Eval{}, errors.New("optimize: grid too large")
	}
	vars, base := Vars(d0)
	best := Eval{Score: math.Inf(-1)}
	var bestX []float64
	idx := make([]int, dims)
	for {
		d := base.Clone()
		x := make([]float64, len(vars))
		for i, v := range vars {
			x[i] = v.Get(base)
			if i < dims {
				x[i] = v.Lo + (v.Hi-v.Lo)*float64(idx[i])/float64(steps-1)
				v.Set(d, x[i])
			}
		}
		if e := o.Score(d); e.Score > best.Score {
			best, bestX = e, x
		}
		k := 0
		for k < dims {
			idx[k]++
			if idx[k] < steps {
				break
			}
			idx[k] = 0
			k++
		}
		if k == dims {
			break
		}
	}
	return bestX, best, nil
}

func spread(a, b []float64) float64 {
	s := 0.0
	for i := range a {
		s = math.Max(s, math.Abs(a[i]-b[i]))
	}
	return s
}

func clamp01(x float64) float64 {
	if math.IsNaN(x) {
		return 0.5
	}
	return math.Max(0, math.Min(1, x))
}

func mean(x []float64) float64 {
	s := 0.0
	for _, v := range x {
		s += v
	}
	return s / float64(len(x))
}

func std(x []float64) float64 {
	m := mean(x)
	s := 0.0
	for _, v := range x {
		s += (v - m) * (v - m)
	}
	if len(x) < 2 {
		return 0
	}
	return math.Sqrt(s / float64(len(x)-1))
}
