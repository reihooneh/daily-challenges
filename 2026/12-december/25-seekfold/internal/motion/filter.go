package motion

import (
	"math"
	"runtime"
	"sort"
	"sync"

	"github.com/reihooneh/daily-challenges/seekfold/internal/scenario"
)

// State is the unnormalised joint distribution over hypothesis, layer
// (moving or stopped) and cell, plus a "rest of world" mass per hypothesis
// for people who walked off the map. Its total is the marginal likelihood
// of everything observed so far.
type State struct {
	T    float64 // hours since last seen
	Mov  [][]float64
	Stop [][]float64
	Row  []float64
}

// NewState places the person at the last-seen point (spread by a Gaussian of
// sigma cells over passable cells), weighted by each hypothesis' prior.
func (m *Model) NewState(sigma float64) *State {
	g := m.G
	n := g.W * g.H
	st := &State{Row: make([]float64, len(m.Hyps))}
	base := make([]float64, n)
	if sigma <= 0 {
		base[m.IPP] = 1
	} else {
		x0, y0 := m.IPP%g.W, m.IPP/g.W
		sum := 0.0
		for i := 0; i < n; i++ {
			if !g.Pass[i] || math.IsInf(m.Travel[i], 1) {
				continue
			}
			dx, dy := float64(i%g.W-x0), float64(i/g.W-y0)
			w := math.Exp(-(dx*dx + dy*dy) / (2 * sigma * sigma))
			if w < 1e-12 {
				continue
			}
			base[i] = w
			sum += w
		}
		for i := range base {
			base[i] /= sum
		}
	}
	for _, h := range m.Hyps {
		v := make([]float64, n)
		for i := range v {
			v[i] = base[i] * h.Prior
		}
		st.Mov = append(st.Mov, v)
		st.Stop = append(st.Stop, make([]float64, n))
	}
	return st
}

// Clone deep-copies a state.
func (st *State) Clone() *State {
	c := &State{T: st.T, Row: append([]float64(nil), st.Row...)}
	for k := range st.Mov {
		c.Mov = append(c.Mov, append([]float64(nil), st.Mov[k]...))
		c.Stop = append(c.Stop, append([]float64(nil), st.Stop[k]...))
	}
	return c
}

// Total is the sum of all mass (the marginal likelihood so far).
func (st *State) Total() float64 {
	t := 0.0
	for k := range st.Mov {
		t += st.HypMass(k)
	}
	return t
}

// HypMass is hypothesis k's unnormalised mass including rest of world.
func (st *State) HypMass(k int) float64 {
	s := st.Row[k]
	for i, v := range st.Mov[k] {
		s += v + st.Stop[k][i]
	}
	return s
}

// Advance moves the state forward by a number of hours (a multiple of the
// 15-minute tick) under every hypothesis. Hypotheses are independent, so
// they run in parallel.
func (m *Model) Advance(st *State, hours float64) {
	ticks := int(math.Round(hours / scenario.Tick))
	n := m.G.W * m.G.H
	Parallel(len(m.Hyps), func(k int) {
		h := m.Hyps[k]
		buf := make([]float64, n)
		t := st.T
		dt := scenario.Tick / float64(h.nsub)
		mov, stop := st.Mov[k], st.Stop[k]
		left := 0.0
		for s := 0; s < ticks*h.nsub; s++ {
			left += m.moveForward(h, mov, buf, dt)
			mov, buf = buf, mov
			ps := h.stopProb(t, dt)
			if ps > 0 {
				for i, v := range mov {
					if v != 0 {
						stop[i] += v * ps
						mov[i] = v * (1 - ps)
					}
				}
			}
			t += dt
		}
		st.Mov[k] = mov
		st.Row[k] += left
	})
	st.T += float64(ticks) * scenario.Tick
}

// Parallel runs f(0..n-1) on up to GOMAXPROCS goroutines.
func Parallel(n int, f func(k int)) {
	workers := runtime.GOMAXPROCS(0)
	if workers > n {
		workers = n
	}
	if workers <= 1 {
		for k := 0; k < n; k++ {
			f(k)
		}
		return
	}
	var wg sync.WaitGroup
	next := make(chan int)
	for w := 0; w < workers; w++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			for k := range next {
				f(k)
			}
		}()
	}
	for k := 0; k < n; k++ {
		next <- k
	}
	close(next)
	wg.Wait()
}

// moveForward pushes mass one substep: out[j] += in[i]*p_ij. It returns the
// mass that left the map.
func (m *Model) moveForward(h *Hyp, in, out []float64, dt float64) float64 {
	for i := range out {
		out[i] = 0
	}
	left := 0.0
	for i, v := range in {
		if v == 0 {
			continue
		}
		stay := 1.0
		r := h.rate[i*8 : i*8+8]
		for d := 0; d < 8; d++ {
			if r[d] == 0 {
				continue
			}
			p := r[d] * dt
			stay -= p
			if j := m.nbr[i*8+d]; j >= 0 {
				out[j] += v * p
			} else {
				left += v * p
			}
		}
		out[i] += v * stay
	}
	return left
}

// moveBackward pulls a value function one substep: out[i] = sum_j p_ij in[j]
// with off-map targets worth offMap.
func (m *Model) moveBackward(h *Hyp, in, out []float64, dt, offMap float64) {
	for i := range out {
		r := h.rate[i*8 : i*8+8]
		stay := 1.0
		acc := 0.0
		for d := 0; d < 8; d++ {
			if r[d] == 0 {
				continue
			}
			p := r[d] * dt
			stay -= p
			if j := m.nbr[i*8+d]; j >= 0 {
				acc += p * in[j]
			} else {
				acc += p * offMap
			}
		}
		out[i] = acc + stay*in[i]
	}
}

// Backward maps value functions (the probability of never being detected
// by the searches that follow, for a person in each cell and layer at the
// end of the window) back to the start of a window of the given length
// that starts at time t0. bMov and bStop are replaced.
func (m *Model) Backward(k int, bMov, bStop []float64, t0, hours float64) ([]float64, []float64) {
	h := m.Hyps[k]
	ticks := int(math.Round(hours / scenario.Tick))
	dt := scenario.Tick / float64(h.nsub)
	steps := ticks * h.nsub
	mov := append([]float64(nil), bMov...)
	stop := bStop // the stopped layer is unchanged by moving backwards
	buf := make([]float64, len(mov))
	for s := steps - 1; s >= 0; s-- {
		t := t0 + float64(s)*dt
		ps := h.stopProb(t, dt)
		if ps > 0 {
			for i := range mov {
				mov[i] = (1-ps)*mov[i] + ps*stop[i]
			}
		}
		m.moveBackward(h, mov, buf, dt, 1)
		mov, buf = buf, mov
	}
	return mov, append([]float64(nil), stop...)
}

// Detect applies an unsuccessful search with coverage cov[i] in every cell
// (probability of missing a person there is exp(-cov)). Both layers are
// searched; the rest of world is not.
func (st *State) Detect(cov []float64) {
	for k := range st.Mov {
		for i, c := range cov {
			if c > 0 {
				f := math.Exp(-c)
				st.Mov[k][i] *= f
				st.Stop[k][i] *= f
			}
		}
	}
}

// Clue multiplies by the clue likelihood 1 + (LR-1)·exp(-d²/2σ²).
func (m *Model) Clue(st *State, c scenario.Clue) {
	g := m.G
	for k := range st.Mov {
		for i := range st.Mov[k] {
			dx, dy := float64(i%g.W-c.X), float64(i/g.W-c.Y)
			l := 1 + (c.LR-1)*math.Exp(-(dx*dx+dy*dy)/(2*c.Sigma*c.Sigma))
			st.Mov[k][i] *= l
			st.Stop[k][i] *= l
		}
	}
}

// Map returns the normalised probability of each cell (both layers, all
// hypotheses) and the probability that the person has left the map.
func (st *State) Map() ([]float64, float64) {
	n := len(st.Mov[0])
	p := make([]float64, n)
	row := 0.0
	for k := range st.Mov {
		for i := 0; i < n; i++ {
			p[i] += st.Mov[k][i] + st.Stop[k][i]
		}
		row += st.Row[k]
	}
	tot := row
	for _, v := range p {
		tot += v
	}
	if tot <= 0 {
		return p, 0
	}
	for i := range p {
		p[i] /= tot
	}
	return p, row / tot
}

// Posterior returns each hypothesis' posterior probability.
func (st *State) Posterior() []float64 {
	w := make([]float64, len(st.Mov))
	tot := 0.0
	for k := range w {
		w[k] = st.HypMass(k)
		tot += w[k]
	}
	for k := range w {
		if tot > 0 {
			w[k] /= tot
		}
	}
	return w
}

// Normalize rescales the state so its total is 1 (keeping ratios).
func (st *State) Normalize() float64 {
	t := st.Total()
	if t <= 0 {
		return t
	}
	for k := range st.Mov {
		for i := range st.Mov[k] {
			st.Mov[k][i] /= t
			st.Stop[k][i] /= t
		}
		st.Row[k] /= t
	}
	return t
}

// Event is something that happened before now: a search or a clue.
type Event struct {
	Hour   float64
	Search *scenario.Search
	Clue   *scenario.Clue
	Cov    []float64 // coverage per cell for a search
}

// EventLog records how each event changed the evidence.
type EventLog struct {
	Hour     float64
	Label    string
	Evidence float64 // likelihood of the observation given everything before it
}

// Replay runs the filter from the moment the person was last seen until now,
// applying searches and clues at their times. rates are the segment coverage
// rates per searcher-hour.
func (m *Model) Replay(s *scenario.Scenario, rates []float64) (*State, []EventLog) {
	st := m.NewState(s.IPP.Sigma)
	var evs []Event
	for i := range s.Searches {
		q := &s.Searches[i]
		k := sortSearch(m.G.SegNames, q.Segment)
		c := q.Effort * rates[k]
		if q.POD > 0 {
			c = -math.Log(1 - q.POD)
		}
		cov := make([]float64, m.G.W*m.G.H)
		for _, i := range m.G.SegCells[k] {
			cov[i] = c
		}
		evs = append(evs, Event{Hour: q.Hour, Search: q, Cov: cov})
	}
	for i := range s.Clues {
		evs = append(evs, Event{Hour: s.Clues[i].Hour, Clue: &s.Clues[i]})
	}
	sort.SliceStable(evs, func(a, b int) bool { return evs[a].Hour < evs[b].Hour })
	var log []EventLog
	for _, e := range evs {
		m.Advance(st, e.Hour-st.T)
		before := st.Total()
		var label string
		if e.Search != nil {
			st.Detect(e.Cov)
			label = "search " + e.Search.Segment
		} else {
			m.Clue(st, *e.Clue)
			label = "clue"
			if e.Clue.Note != "" {
				label += ": " + e.Clue.Note
			}
		}
		log = append(log, EventLog{Hour: e.Hour, Label: label, Evidence: st.Total() / before})
	}
	m.Advance(st, s.HoursSinceLastSeen-st.T)
	return st, log
}

func sortSearch(names []string, seg string) int {
	return sort.SearchStrings(names, seg)
}
