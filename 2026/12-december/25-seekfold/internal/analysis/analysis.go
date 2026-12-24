// Package analysis measures maps and plans: MapScore (Cawi and Twardy's
// rank-based score for a probability map against the place a person was
// found), highest-probability regions, a distance-ring baseline map,
// probability of area per segment, and a Monte Carlo study of how a plan's
// probability of success depends on uncertain sweep widths.
package analysis

import (
	"math"
	"math/rand/v2"
	"sort"

	"github.com/reihooneh/daily-challenges/seekfold/internal/motion"
	"github.com/reihooneh/daily-challenges/seekfold/internal/search"
	"github.com/reihooneh/daily-challenges/seekfold/internal/terrain"
)

// MapScore is (cells with lower probability - cells with higher
// probability) / (passable cells - 1), in [-1, 1]. A map that puts the find
// cell at the top scores 1; a flat map scores 0. Ties count as neither,
// which is what makes a flat map score exactly 0.
func MapScore(p []float64, pass []bool, find int) float64 {
	lower, higher, n := 0, 0, 0
	pf := p[find]
	for i, v := range p {
		if !pass[i] {
			continue
		}
		n++
		if i == find {
			continue
		}
		switch {
		case v < pf:
			lower++
		case v > pf:
			higher++
		}
	}
	if n <= 1 {
		return 0
	}
	return float64(lower-higher) / float64(n-1)
}

// HPD returns a mask of the smallest set of cells holding at least frac of
// the in-map probability, and its cell count.
func HPD(p []float64, frac float64) ([]bool, int) {
	idx := make([]int, 0, len(p))
	tot := 0.0
	for i, v := range p {
		if v > 0 {
			idx = append(idx, i)
			tot += v
		}
	}
	sort.Slice(idx, func(a, b int) bool {
		if p[idx[a]] != p[idx[b]] {
			return p[idx[a]] > p[idx[b]]
		}
		return idx[a] < idx[b]
	})
	mask := make([]bool, len(p))
	acc, cnt := 0.0, 0
	for _, i := range idx {
		if acc >= frac*tot {
			break
		}
		mask[i] = true
		acc += p[i]
		cnt++
	}
	return mask, cnt
}

// RingMap is the classic distance-ring map with the same straight-line
// distance distribution as the reference map p: the probability in each
// distance band is kept, but spread evenly over the passable cells of the
// band. Comparing p with RingMap(p) isolates what terrain and behaviour add.
func RingMap(g *terrain.Grid, p []float64, ipp int, bandCells float64) []float64 {
	x0, y0 := ipp%g.W, ipp/g.W
	band := func(i int) int {
		dx, dy := float64(i%g.W-x0), float64(i/g.W-y0)
		return int(math.Sqrt(dx*dx+dy*dy) / bandCells)
	}
	mass := map[int]float64{}
	cnt := map[int]int{}
	for i, v := range p {
		if !g.Pass[i] {
			continue
		}
		b := band(i)
		mass[b] += v
		cnt[b]++
	}
	out := make([]float64, len(p))
	for i := range p {
		if g.Pass[i] {
			b := band(i)
			out[i] = mass[b] / float64(cnt[b])
		}
	}
	return out
}

// SegmentPOA sums the map over each segment.
func SegmentPOA(g *terrain.Grid, p []float64) []float64 {
	out := make([]float64, len(g.SegNames))
	for s, cells := range g.SegCells {
		for _, i := range cells {
			out[s] += p[i]
		}
	}
	return out
}

// Quantiles returns the q-quantiles of xs (xs is sorted in place).
func Quantiles(xs []float64, qs ...float64) []float64 {
	sort.Float64s(xs)
	out := make([]float64, len(qs))
	for k, q := range qs {
		if len(xs) == 0 {
			continue
		}
		pos := q * float64(len(xs)-1)
		lo := int(math.Floor(pos))
		hi := int(math.Ceil(pos))
		f := pos - float64(lo)
		out[k] = xs[lo]*(1-f) + xs[hi]*f
	}
	return out
}

// SweepUncertainty re-evaluates a fixed plan with every segment's coverage
// rate multiplied by an independent log-normal factor (median 1, log
// standard deviation sigma), as field sweep-width estimates are uncertain.
// Common random numbers make results reproducible for a seed. It returns
// the final POS of each sample.
func SweepUncertainty(m *motion.Model, st0 *motion.State, spec search.Spec, effort [][]float64, samples int, sigma float64, seed uint64) []float64 {
	rng := rand.New(rand.NewPCG(seed, 0x5eedf01d))
	out := make([]float64, 0, samples)
	for k := 0; k < samples; k++ {
		sp := spec
		sp.Rate = make([]float64, len(spec.Rate))
		for s := range sp.Rate {
			sp.Rate[s] = spec.Rate[s] * math.Exp(sigma*rng.NormFloat64())
		}
		cum, _ := search.Evaluate(m, st0, sp, effort)
		out = append(out, cum[len(cum)-1])
	}
	return out
}

// Wilson returns the Wilson score 95% interval for k successes in n trials.
func Wilson(k, n int) (float64, float64) {
	if n == 0 {
		return 0, 1
	}
	z := 1.959963984540054
	p := float64(k) / float64(n)
	nn := float64(n)
	den := 1 + z*z/nn
	c := (p + z*z/(2*nn)) / den
	h := z * math.Sqrt(p*(1-p)/nn+z*z/(4*nn*nn)) / den
	return math.Max(0, c-h), math.Min(1, c+h)
}

// Temper flattens (tau < 1) or sharpens (tau > 1) a map: p^tau,
// renormalised to the same in-map total. Rank-based scores such as MapScore
// are unchanged; only the size of the highest-probability regions moves.
// This is temperature scaling (Guo et al. 2017), used to correct the
// overconfidence a misspecified movement model produces.
func Temper(p []float64, tau float64) []float64 {
	out := make([]float64, len(p))
	tot, tot2 := 0.0, 0.0
	for i, v := range p {
		tot += v
		if v > 0 {
			out[i] = math.Pow(v, tau)
			tot2 += out[i]
		}
	}
	if tot2 == 0 {
		return out
	}
	for i := range out {
		out[i] *= tot / tot2
	}
	return out
}

// FitTemper picks tau from a grid to make the 50% and 90% regions hold the
// truth as often as they claim, on a set of maps with known true cells.
func FitTemper(maps [][]float64, truth []int, grid []float64) (best float64, cov50, cov90 float64) {
	bestErr := math.Inf(1)
	for _, tau := range grid {
		c50, c90 := Coverage(maps, truth, tau)
		e := math.Abs(c50-0.5) + math.Abs(c90-0.9)
		if e < bestErr-1e-12 {
			best, bestErr, cov50, cov90 = tau, e, c50, c90
		}
	}
	return best, cov50, cov90
}

// Coverage is the share of cases whose true cell lies in the tempered map's
// 50% and 90% regions.
func Coverage(maps [][]float64, truth []int, tau float64) (float64, float64) {
	h50, h90 := 0, 0
	for k, p := range maps {
		q := Temper(p, tau)
		if m, _ := HPD(q, 0.5); m[truth[k]] {
			h50++
		}
		if m, _ := HPD(q, 0.9); m[truth[k]] {
			h90++
		}
	}
	n := float64(max(1, len(maps)))
	return float64(h50) / n, float64(h90) / n
}
