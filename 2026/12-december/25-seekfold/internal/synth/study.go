package synth

import (
	"math"
	"math/rand/v2"

	"github.com/reihooneh/daily-challenges/seekfold/internal/analysis"
	"github.com/reihooneh/daily-challenges/seekfold/internal/motion"
	"github.com/reihooneh/daily-challenges/seekfold/internal/search"
	"github.com/reihooneh/daily-challenges/seekfold/internal/terrain"
)

// Planner names in the study, in report order.
var Planners = []string{"FAB (Seekfold)", "Myopic re-planning", "Static POA map", "Uniform by area"}

// StudyResult summarises a validation study.
type StudyResult struct {
	N, InMap          int
	MapScore          []float64 // Seekfold map, per in-map case
	RingScore         []float64 // distance-ring map with the same distances
	HPD50, HPD90      int       // in-map cases whose true cell was in the region
	HPD50Frac, HPD90F float64   // mean share of passable cells in the region
	Found             []int     // per planner
	PredPOS           []float64 // per planner, mean predicted final POS
	LeftMap           int
	// Temperature scaling fitted on the first half of the in-map cases and
	// checked on the second half.
	Tau                  float64
	HoldN                int
	HoldRaw50, HoldRaw90 float64
	HoldCal50, HoldCal90 float64
}

// TauGrid is the set of temperatures the study tries.
var TauGrid = []float64{1, 0.9, 0.8, 0.7, 0.6, 0.5, 0.45, 0.4, 0.35, 0.3}

// Study runs n synthetic searches with a fixed seed.
func Study(n int, seed uint64, o Options) StudyResult {
	rng := rand.New(rand.NewPCG(seed, 0xa11ce))
	r := StudyResult{N: n, Found: make([]int, len(Planners)), PredPOS: make([]float64, len(Planners))}
	var maps [][]float64
	var truth []int
	for c := 0; c < n; c++ {
		s := Scenario(rng, o)
		g := terrain.FromScenario(s)
		m := motion.New(s, g)
		horizon := s.HoursSinceLastSeen + float64(s.Plan.Periods)*s.Plan.PeriodHours
		w := Simulate(rng, s, g, horizon)
		st, _ := m.Replay(s, g.SegmentRates(s.Plan.SweepWidth, s.Plan.SearcherSpeedKmh))
		st.Normalize()
		p, _ := st.Map()
		now := w.At(s.HoursSinceLastSeen)
		if now >= 0 {
			r.InMap++
			maps = append(maps, p)
			truth = append(truth, now)
			r.MapScore = append(r.MapScore, analysis.MapScore(p, g.Pass, now))
			ring := analysis.RingMap(g, p, m.IPP, 2)
			r.RingScore = append(r.RingScore, analysis.MapScore(ring, g.Pass, now))
			for _, q := range []struct {
				f   float64
				hit *int
				fr  *float64
			}{{0.5, &r.HPD50, &r.HPD50Frac}, {0.9, &r.HPD90, &r.HPD90F}} {
				mask, cnt := analysis.HPD(p, q.f)
				if mask[now] {
					*q.hit++
				}
				*q.fr += float64(cnt) / float64(countTrue(g.Pass))
			}
		} else {
			r.LeftMap++
		}
		spec := search.Spec{Periods: s.Plan.Periods, PeriodHours: s.Plan.PeriodHours,
			Budget: s.Plan.Effort, Rate: g.SegmentRates(s.Plan.SweepWidth, s.Plan.SearcherSpeedKmh), GapTol: 0.005}
		fab, err := search.FAB(m, st, spec)
		if err != nil {
			continue
		}
		plans := []*search.Result{fab, search.Myopic(m, st, spec), search.Static(m, st, spec), search.Uniform(m, st, spec)}
		// Common random numbers: the same detection draws for every planner.
		us := make([]float64, spec.Periods)
		for t := range us {
			us[t] = rng.Float64()
		}
		for k, pl := range plans {
			r.PredPOS[k] += pl.CumPOS[len(pl.CumPOS)-1]
			for t := 0; t < spec.Periods; t++ {
				cell := w.At(s.HoursSinceLastSeen + float64(t+1)*spec.PeriodHours)
				if cell < 0 || g.Seg[cell] < 0 {
					continue
				}
				seg := g.Seg[cell]
				if us[t] < 1-math.Exp(-pl.Effort[t][seg]*spec.Rate[seg]) {
					r.Found[k]++
					break
				}
			}
		}
	}
	for k := range r.PredPOS {
		r.PredPOS[k] /= float64(n)
	}
	if h := len(maps) / 2; h >= 2 {
		r.Tau, _, _ = analysis.FitTemper(maps[:h], truth[:h], TauGrid)
		r.HoldN = len(maps) - h
		r.HoldRaw50, r.HoldRaw90 = analysis.Coverage(maps[h:], truth[h:], 1)
		r.HoldCal50, r.HoldCal90 = analysis.Coverage(maps[h:], truth[h:], r.Tau)
	}
	if r.InMap > 0 {
		r.HPD50Frac /= float64(r.InMap)
		r.HPD90F /= float64(r.InMap)
	}
	return r
}

func countTrue(b []bool) int {
	n := 0
	for _, v := range b {
		if v {
			n++
		}
	}
	return n
}

// Mean of a slice.
func Mean(xs []float64) float64 {
	if len(xs) == 0 {
		return 0
	}
	s := 0.0
	for _, x := range xs {
		s += x
	}
	return s / float64(len(xs))
}

// SE is the standard error of the mean.
func SE(xs []float64) float64 {
	if len(xs) < 2 {
		return 0
	}
	m := Mean(xs)
	s := 0.0
	for _, x := range xs {
		s += (x - m) * (x - m)
	}
	return math.Sqrt(s / float64(len(xs)-1) / float64(len(xs)))
}
