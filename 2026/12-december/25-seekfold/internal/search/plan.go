// Package search allocates search effort.
//
// Stone solves the one-period problem exactly: with exponential detection
// (Koopman's random search), minimise sum_s G_s exp(-r_s e_s) subject to
// sum_s e_s = E and 0 <= e_s <= cap. Its KKT conditions give
// e_s = clamp(ln(G_s r_s / lambda) / r_s, 0, cap), and lambda is found by
// bisection (Stone 1975, Theory of Optimal Search, ch. 2).
//
// FAB solves the multi-period problem for a moving target (Brown 1980,
// Washburn 1983): with forward vectors (where the undetected person is just
// before each search) and backward vectors (the chance of escaping every
// later search from each cell), the objective restricted to one period is
// again a Stone problem with G_s = sum over cells of forward x backward.
// Cycling through the periods never increases the probability of
// non-detection; because that probability is convex in the efforts, the
// fixed point is the global optimum.
package search

import (
	"errors"
	"math"
	"sort"
	"time"

	"github.com/reihooneh/daily-challenges/seekfold/internal/motion"
)

// Parallel is motion.Parallel.
var Parallel = motion.Parallel

// Stone returns the optimal allocation of budget E over segments with
// weights G (probability-like, >= 0), coverage rates r (> 0 to be useful)
// and a per-segment cap (0 = none).
func Stone(G, r []float64, E, capE float64) []float64 {
	n := len(G)
	e := make([]float64, n)
	if E <= 0 {
		return e
	}
	cp := capE
	if cp <= 0 {
		cp = math.Inf(1)
	}
	useful := 0
	hi := 0.0
	for s := 0; s < n; s++ {
		if G[s] > 0 && r[s] > 0 {
			useful++
			hi = math.Max(hi, G[s]*r[s])
		}
	}
	if useful == 0 {
		return e
	}
	if !math.IsInf(cp, 1) && cp*float64(useful) <= E {
		for s := 0; s < n; s++ {
			if G[s] > 0 && r[s] > 0 {
				e[s] = cp
			}
		}
		return e
	}
	alloc := func(logLam float64) float64 {
		tot := 0.0
		for s := 0; s < n; s++ {
			if G[s] <= 0 || r[s] <= 0 {
				e[s] = 0
				continue
			}
			v := (math.Log(G[s]*r[s]) - logLam) / r[s]
			e[s] = math.Min(cp, math.Max(0, v))
			tot += e[s]
		}
		return tot
	}
	hiL := math.Log(hi)
	loL := hiL - 1
	for alloc(loL) < E {
		loL -= 2 * (hiL - loL)
		if loL < -2000 {
			break
		}
	}
	for it := 0; it < 200; it++ {
		mid := 0.5 * (loL + hiL)
		if alloc(mid) > E {
			loL = mid
		} else {
			hiL = mid
		}
		if hiL-loL < 1e-13 {
			break
		}
	}
	tot := alloc(hiL)
	// Put the bisection's last crumb of budget where it helps most, keeping caps.
	if rem := E - tot; rem > 0 {
		best, bv := -1, -1.0
		for s := 0; s < n; s++ {
			if r[s] > 0 && e[s] < cp {
				v := G[s] * r[s] * math.Exp(-r[s]*e[s])
				if v > bv {
					best, bv = s, v
				}
			}
		}
		if best >= 0 {
			e[best] = math.Min(cp, e[best]+rem)
		}
	}
	return e
}

// Spec describes the planning problem.
type Spec struct {
	Periods     int
	PeriodHours float64
	Budget      []float64 // searcher-hours per period
	Rate        []float64 // coverage per searcher-hour, per segment
	Cap         float64   // per segment per period (0 = none)
	MaxIter     int
	Tol         float64   // stop when a sweep improves the miss probability by less than this (relative)
	GapTol      float64   // stop when the certified gap to the optimum is below this (default 0.002)
	Deadline    time.Time // zero = none
}

// Result is a plan and how good it is.
type Result struct {
	Effort     [][]float64 // [period][segment]
	CumPOS     []float64   // probability found by the end of each period
	HypMiss    []float64   // probability of never being found, per hypothesis (conditional)
	Iterations int         // FAB sweeps after the warm start
	History    []float64   // miss probability of each certified plan
	Gap        float64     // certified bound: miss - optimal miss <= Gap
}

// ErrDeadline is returned when the time limit is reached.
var ErrDeadline = errors.New("search: time limit reached")

// coverage expands a segment allocation into per-cell coverage.
func coverage(m *motion.Model, e, rate []float64) []float64 {
	cov := make([]float64, m.G.W*m.G.H)
	for s, cells := range m.G.SegCells {
		c := e[s] * rate[s]
		if c == 0 {
			continue
		}
		for _, i := range cells {
			cov[i] = c
		}
	}
	return cov
}

// Evaluate plays a fixed plan forward from a normalised state and returns
// the cumulative probability of success after each period and the
// conditional miss probability under each hypothesis.
func Evaluate(m *motion.Model, st0 *motion.State, spec Spec, effort [][]float64) ([]float64, []float64) {
	st := st0.Clone()
	tot0 := st.Total()
	hyp0 := make([]float64, len(m.Hyps))
	for k := range hyp0 {
		hyp0[k] = st.HypMass(k)
	}
	cum := make([]float64, spec.Periods)
	for t := 0; t < spec.Periods; t++ {
		m.Advance(st, spec.PeriodHours)
		st.Detect(coverage(m, effort[t], spec.Rate))
		cum[t] = 1 - st.Total()/tot0
	}
	miss := make([]float64, len(m.Hyps))
	for k := range miss {
		if hyp0[k] > 0 {
			miss[k] = st.HypMass(k) / hyp0[k]
		}
	}
	return cum, miss
}

// segmentWeights sums forward x backward over each segment's cells.
func segmentWeights(m *motion.Model, st *motion.State, bMov, bStop [][]float64) []float64 {
	G := make([]float64, len(m.G.SegNames))
	for s, cells := range m.G.SegCells {
		acc := 0.0
		for k := range m.Hyps {
			mv, sp := st.Mov[k], st.Stop[k]
			for _, i := range cells {
				if bMov == nil {
					acc += mv[i] + sp[i]
				} else {
					acc += mv[i]*bMov[k][i] + sp[i]*bStop[k][i]
				}
			}
		}
		G[s] = acc
	}
	return G
}

// FAB finds the optimal plan for a moving target. st0 is the posterior now.
func FAB(m *motion.Model, st0 *motion.State, spec Spec) (*Result, error) {
	P := spec.Periods
	if spec.MaxIter <= 0 {
		spec.MaxIter = 40
	}
	if spec.Tol <= 0 {
		spec.Tol = 1e-7
	}
	if spec.GapTol <= 0 {
		spec.GapTol = 2e-3
	}
	// Warm start from the myopic plan.
	effort := Myopic(m, st0, spec).Effort
	n := m.G.W * m.G.H
	H := len(m.Hyps)
	tot0 := st0.Total()
	res := &Result{}
	prev := math.Inf(1)
	for it := 0; ; it++ {
		if !spec.Deadline.IsZero() && time.Now().After(spec.Deadline) {
			return nil, ErrDeadline
		}
		// Backward sweep: B[t] = escape probability of searches t+1..P from
		// each cell just after search t.
		bm := make([][][]float64, P)
		bs := make([][][]float64, P)
		bm[P-1], bs[P-1] = make([][]float64, H), make([][]float64, H)
		for k := 0; k < H; k++ {
			bm[P-1][k] = ones(n)
			bs[P-1][k] = ones(n)
		}
		for t := P - 1; t >= 1; t-- {
			cov := coverage(m, effort[t], spec.Rate)
			bm[t-1], bs[t-1] = make([][]float64, H), make([][]float64, H)
			t0 := st0.T + float64(t)*spec.PeriodHours
			Parallel(H, func(k int) {
				vm := make([]float64, n)
				vs := make([]float64, n)
				for i := 0; i < n; i++ {
					f := math.Exp(-cov[i])
					vm[i] = f * bm[t][k][i]
					vs[i] = f * bs[t][k][i]
				}
				bm[t-1][k], bs[t-1][k] = m.Backward(k, vm, vs, t0, spec.PeriodHours)
			})
		}
		// Certify the current plan: forward vectors with the plan unchanged
		// give the exact gradient, and the Frank-Wolfe gap bounds how far
		// the plan's miss probability can be above the optimum.
		st := st0.Clone()
		gap := 0.0
		for t := 0; t < P; t++ {
			m.Advance(st, spec.PeriodHours)
			G := segmentWeights(m, st, bm[t], bs[t])
			gap += FWGap(G, spec.Rate, effort[t], spec.Budget[t], spec.Cap) / tot0
			st.Detect(coverage(m, effort[t], spec.Rate))
		}
		miss := st.Total() / tot0
		res.History = append(res.History, miss)
		res.Gap = gap
		res.Iterations = it
		if gap <= spec.GapTol || prev-miss < spec.Tol*math.Max(miss, 1e-12) || it >= spec.MaxIter {
			break
		}
		prev = miss
		// FAB sweep: re-optimise each period with the others fixed.
		st = st0.Clone()
		for t := 0; t < P; t++ {
			m.Advance(st, spec.PeriodHours)
			G := segmentWeights(m, st, bm[t], bs[t])
			effort[t] = Stone(G, spec.Rate, spec.Budget[t], spec.Cap)
			st.Detect(coverage(m, effort[t], spec.Rate))
		}
	}
	res.Effort = effort
	res.CumPOS, res.HypMiss = Evaluate(m, st0, spec, effort)
	return res, nil
}

// FWGap is one period's Frank-Wolfe duality gap. With G the forward x
// backward weights, the gradient of the miss probability with respect to
// e_s is -r_s G_s exp(-r_s e_s). The gap is the gradient's inner product
// with (e - v), where v is the feasible allocation minimising the linear
// model (budget poured into the steepest segments, up to the cap). By
// convexity, the sum over periods is an upper bound on miss - optimum.
func FWGap(G, r, e []float64, E, capE float64) float64 {
	n := len(G)
	grad := make([]float64, n)
	cur := 0.0
	idx := make([]int, 0, n)
	for s := 0; s < n; s++ {
		grad[s] = -r[s] * G[s] * math.Exp(-r[s]*e[s])
		cur += grad[s] * e[s]
		idx = append(idx, s)
	}
	sort.Slice(idx, func(a, b int) bool { return grad[idx[a]] < grad[idx[b]] })
	best, left := 0.0, E
	for _, s := range idx {
		if left <= 0 || grad[s] >= 0 {
			break
		}
		take := left
		if capE > 0 {
			take = math.Min(take, capE)
		}
		best += grad[s] * take
		left -= take
	}
	return math.Max(0, cur-best)
}

func ones(n int) []float64 {
	v := make([]float64, n)
	for i := range v {
		v[i] = 1
	}
	return v
}

// Myopic optimises each period for that period alone (no look-ahead): the
// usual practice of re-planning on the current probability map.
func Myopic(m *motion.Model, st0 *motion.State, spec Spec) *Result {
	st := st0.Clone()
	effort := make([][]float64, spec.Periods)
	for t := 0; t < spec.Periods; t++ {
		m.Advance(st, spec.PeriodHours)
		G := segmentWeights(m, st, nil, nil)
		effort[t] = Stone(G, spec.Rate, spec.Budget[t], spec.Cap)
		st.Detect(coverage(m, effort[t], spec.Rate))
	}
	r := &Result{Effort: effort, Iterations: 1}
	r.CumPOS, r.HypMiss = Evaluate(m, st0, spec, effort)
	return r
}

// Static optimises every period on today's map only, ignoring that the
// person moves and that earlier periods have already searched: what a
// planner does with one printed probability-of-area map.
func Static(m *motion.Model, st0 *motion.State, spec Spec) *Result {
	G := segmentWeights(m, st0, nil, nil)
	effort := make([][]float64, spec.Periods)
	for t := range effort {
		effort[t] = Stone(G, spec.Rate, spec.Budget[t], spec.Cap)
	}
	r := &Result{Effort: effort, Iterations: 1}
	r.CumPOS, r.HypMiss = Evaluate(m, st0, spec, effort)
	return r
}

// Uniform spreads each period's effort in proportion to searchable area.
func Uniform(m *motion.Model, st0 *motion.State, spec Spec) *Result {
	nS := len(m.G.SegNames)
	area := make([]float64, nS)
	tot := 0.0
	for s := 0; s < nS; s++ {
		if spec.Rate[s] > 0 {
			area[s] = m.G.PassableArea(s)
			tot += area[s]
		}
	}
	effort := make([][]float64, spec.Periods)
	for t := range effort {
		effort[t] = make([]float64, nS)
		for s := 0; s < nS; s++ {
			if tot > 0 {
				effort[t][s] = spec.Budget[t] * area[s] / tot
				if spec.Cap > 0 {
					effort[t][s] = math.Min(effort[t][s], spec.Cap)
				}
			}
		}
	}
	r := &Result{Effort: effort, Iterations: 1}
	r.CumPOS, r.HypMiss = Evaluate(m, st0, spec, effort)
	return r
}
