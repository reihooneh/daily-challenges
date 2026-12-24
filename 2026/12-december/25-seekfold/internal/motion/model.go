// Package motion is the missing-person model and its exact Bayesian filter.
//
// The person is described by a finite set of hypotheses (a movement strategy
// crossed with a walking-speed factor). Under each hypothesis the person is a
// continuous-time Markov chain on the grid, with an extra absorbing "stopped"
// layer (people tire, shelter or become unresponsive: a Weibull stopping
// hazard) and an absorbing "rest of world" state for leaving the map. The
// filter carries an unnormalised probability vector per hypothesis, so
// negative search results and clues update both where the person is and
// which hypothesis is believed, exactly (Bayesian model averaging).
package motion

import (
	"math"

	"github.com/reihooneh/daily-challenges/seekfold/internal/scenario"
	"github.com/reihooneh/daily-challenges/seekfold/internal/terrain"
)

// Desirability strengths for each strategy. Moves are chosen with
// probability proportional to exp(beta * feature).
const (
	BetaRoute   = 2.0 // feature: target is a track cell
	BetaOutward = 2.5 // feature: walking-time gain away from the last-seen point
	BetaUphill  = 1.0 // feature: rise per step, in units of a 10% grade, clipped
	// The "stay" strategy walks at this fraction of speed and stops this much sooner.
	StayMobility = 0.15
	StayStop     = 0.1
	maxStepProb  = 0.85
)

// Hyp is one hypothesis about how the person moves.
type Hyp struct {
	Strategy string
	Speed    float64 // speed factor times the profile speed, km/h
	Factor   float64
	Prior    float64 // normalised over all hypotheses
	Shape    float64 // Weibull stopping hazard
	Scale    float64 // hours
	rate     []float64
	nsub     int // substeps per tick
}

// Model holds the grid and the hypotheses with their transition rates.
type Model struct {
	G      *terrain.Grid
	Hyps   []*Hyp
	nbr    []int32 // N*8, -1 = off map
	Travel []float64
	IPP    int
}

// New builds a model for a validated scenario.
func New(s *scenario.Scenario, g *terrain.Grid) *Model {
	m := &Model{G: g, IPP: s.IPP.Y*g.W + s.IPP.X}
	n := g.W * g.H
	m.nbr = make([]int32, n*8)
	for i := 0; i < n; i++ {
		for d := 0; d < 8; d++ {
			m.nbr[i*8+d] = int32(g.Neighbour(i, d))
		}
	}
	m.Travel = g.TravelHours(m.IPP)
	p := s.Profile
	sw, fw := 0.0, 0.0
	for _, k := range scenario.StrategyNames {
		sw += p.Strategies[k]
	}
	for _, w := range p.SpeedWeights {
		fw += w
	}
	for _, k := range scenario.StrategyNames {
		w := p.Strategies[k]
		if w <= 0 {
			continue
		}
		for fi, f := range p.SpeedFactors {
			h := &Hyp{Strategy: k, Factor: f, Speed: p.SpeedKmh * f,
				Prior: w / sw * p.SpeedWeights[fi] / fw, Shape: p.StopShape, Scale: p.StopScaleHours}
			if k == "stay" {
				h.Speed *= StayMobility
				h.Scale *= StayStop
			}
			m.buildRates(h)
			m.Hyps = append(m.Hyps, h)
		}
	}
	return m
}

// feature returns the log-desirability of a step i -> j (j = -1 off map).
func (m *Model) feature(strategy string, i, j, d int) float64 {
	g := m.G
	switch strategy {
	case "route":
		if j >= 0 && g.Cover[j] == scenario.Track {
			return BetaRoute
		}
	case "outward":
		ti := m.Travel[i]
		if math.IsInf(ti, 1) {
			return 0
		}
		step := g.StepDist(d) / 1000 / terrain.FlatTobler
		var tj float64
		if j < 0 {
			tj = ti + step // leaving the map is moving away
		} else {
			tj = m.Travel[j]
			if math.IsInf(tj, 1) {
				return 0
			}
		}
		x := (tj - ti) / step
		return BetaOutward * math.Max(-1.5, math.Min(1.5, x))
	case "uphill":
		if j < 0 {
			return 0
		}
		x := (g.Elev[j] - g.Elev[i]) / g.StepDist(d) / 0.1
		return BetaUphill * math.Max(-3, math.Min(3, x))
	}
	return 0
}

// buildRates fills the hypothesis' per-direction leaving rates (per hour):
// rate_ij = v_ij/dist_ij * pi_ij, where pi is the strategy's choice
// probability over passable neighbours and v_ij the Tobler speed scaled by
// the hypothesis' speed relative to flat ground.
func (m *Model) buildRates(h *Hyp) {
	g := m.G
	n := g.W * g.H
	h.rate = make([]float64, n*8)
	maxOut := 0.0
	var wts [8]float64
	for i := 0; i < n; i++ {
		if !g.Pass[i] {
			continue
		}
		sum := 0.0
		for d := 0; d < 8; d++ {
			j := int(m.nbr[i*8+d])
			wts[d] = 0
			if g.StepSpeed(i, j, d) <= 0 {
				continue
			}
			wts[d] = math.Exp(m.feature(h.Strategy, i, j, d))
			sum += wts[d]
		}
		if sum == 0 {
			continue
		}
		out := 0.0
		for d := 0; d < 8; d++ {
			if wts[d] == 0 {
				continue
			}
			j := int(m.nbr[i*8+d])
			v := g.StepSpeed(i, j, d) / terrain.FlatTobler * h.Speed // km/h
			r := v * 1000 / g.StepDist(d) * wts[d] / sum
			h.rate[i*8+d] = r
			out += r
		}
		maxOut = math.Max(maxOut, out)
	}
	h.nsub = int(math.Ceil(maxOut * scenario.Tick / maxStepProb))
	if h.nsub < 1 {
		h.nsub = 1
	}
}

// Substeps reports how many substeps per 15-minute tick the hypothesis uses.
func (h *Hyp) Substeps() int { return h.nsub }

// cumHazard is the Weibull cumulative hazard (t/scale)^shape.
func (h *Hyp) cumHazard(t float64) float64 {
	if t <= 0 {
		return 0
	}
	return math.Pow(t/h.Scale, h.Shape)
}

// stopProb is the chance a moving person stops during [t, t+dt].
func (h *Hyp) stopProb(t, dt float64) float64 {
	return 1 - math.Exp(-(h.cumHazard(t+dt) - h.cumHazard(t)))
}
