// Package synth makes synthetic search areas and lost people for testing.
//
// The "true" person is deliberately not the model: it is a continuous
// correlated random walk with heading memory, track snapping and a speed
// drawn from a log-normal (not from the model's three speed factors), so the
// validation study measures the model under misspecification instead of
// grading the model against itself.
package synth

import (
	"math"
	"math/rand/v2"
	"strings"

	"github.com/reihooneh/daily-challenges/seekfold/internal/scenario"
	"github.com/reihooneh/daily-challenges/seekfold/internal/terrain"
)

const segLetters = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789"

// Options control a generated scenario.
type Options struct {
	Side    int
	Cell    float64
	Hours   float64
	SegSide int
	Periods int
}

// Defaults returns options for the example and study.
func Defaults() Options { return Options{Side: 48, Cell: 100, Hours: 4, SegSide: 8, Periods: 4} }

// Scenario generates hilly terrain with forest, scrub, a creek with one
// crossing, two walking tracks, a short cliff line and square segments.
func Scenario(rng *rand.Rand, o Options) *scenario.Scenario {
	n := o.Side
	elev := make([][]float64, n)
	type hill struct{ x, y, a, s float64 }
	var hills []hill
	for k := 0; k < 7; k++ {
		hills = append(hills, hill{rng.Float64() * float64(n), rng.Float64() * float64(n),
			20 + 130*rng.Float64(), 4 + 8*rng.Float64()})
	}
	gx, gy := rng.NormFloat64()*1.5, rng.NormFloat64()*1.5
	for y := 0; y < n; y++ {
		elev[y] = make([]float64, n)
		for x := 0; x < n; x++ {
			v := 300 + gx*float64(x) + gy*float64(y)
			for _, h := range hills {
				dx, dy := float64(x)-h.x, float64(y)-h.y
				v += h.a * math.Exp(-(dx*dx+dy*dy)/(2*h.s*h.s))
			}
			elev[y][x] = math.Round(v*10) / 10
		}
	}
	cover := make([][]byte, n)
	ph1, ph2 := rng.Float64()*6.3, rng.Float64()*6.3
	for y := 0; y < n; y++ {
		cover[y] = make([]byte, n)
		for x := 0; x < n; x++ {
			f := math.Sin(float64(x)/5.3+ph1) + math.Sin(float64(y)/4.1+ph2) + 0.6*math.Sin(float64(x+y)/3.7)
			switch {
			case f > 0.5:
				cover[y][x] = scenario.Forest
			case f < -1.1:
				cover[y][x] = scenario.Scrub
			default:
				cover[y][x] = scenario.Open
			}
		}
	}
	// A creek running north-south with one ford.
	cx := float64(n)*0.62 + rng.Float64()*float64(n)*0.2
	ford := n/4 + rng.IntN(n/2)
	for y := 0; y < n; y++ {
		x := int(cx + 3*math.Sin(float64(y)/6))
		if x >= 0 && x < n && y != ford {
			cover[y][x] = scenario.Water
		}
	}
	// Two tracks: one east-west through the ford row, one north-south.
	ty := ford
	for x := 0; x < n; x++ {
		y := ty + int(math.Round(2*math.Sin(float64(x)/7)))
		if x == int(cx+3*math.Sin(float64(ford)/6)) {
			y = ford
		}
		if y >= 0 && y < n {
			cover[y][x] = scenario.Track
		}
	}
	tx := n/4 + rng.IntN(n/4)
	for y := 0; y < n; y++ {
		x := tx + int(math.Round(2*math.Sin(float64(y)/5)))
		if x >= 0 && x < n && cover[y][x] != scenario.Water {
			cover[y][x] = scenario.Track
		}
	}
	// A short cliff line.
	cy, cx0 := rng.IntN(n), rng.IntN(n/2)
	for k := 0; k < n/4; k++ {
		x := cx0 + k
		if x < n && cover[cy][x] != scenario.Track {
			cover[cy][x] = scenario.Cliff
		}
	}
	segs := make([]string, n)
	per := (n + o.SegSide - 1) / o.SegSide
	for y := 0; y < n; y++ {
		var b strings.Builder
		for x := 0; x < n; x++ {
			k := (y/o.SegSide)*per + x/o.SegSide
			b.WriteByte(segLetters[k%len(segLetters)])
		}
		segs[y] = b.String()
	}
	lc := make([]string, n)
	for y := range cover {
		lc[y] = string(cover[y])
	}
	// The last-seen point: the track cell closest to the centre.
	best, bd := [2]int{n / 2, n / 2}, math.Inf(1)
	for y := 0; y < n; y++ {
		for x := 0; x < n; x++ {
			if cover[y][x] == scenario.Track {
				d := math.Hypot(float64(x-n/2), float64(y-n/2))
				if d < bd {
					best, bd = [2]int{x, y}, d
				}
			}
		}
	}
	eff := make([]float64, o.Periods)
	for i := range eff {
		eff[i] = 24
	}
	s := &scenario.Scenario{
		Name: "Synthetic search area", CellSize: o.Cell, Elevation: elev, Landcover: lc, Segments: segs,
		IPP:                scenario.IPP{X: best[0], Y: best[1], Sigma: 0},
		HoursSinceLastSeen: o.Hours,
		Profile: scenario.Profile{
			Strategies:   map[string]float64{"random": 0.2, "route": 0.3, "outward": 0.2, "uphill": 0.1, "stay": 0.2},
			SpeedKmh:     2.5,
			SpeedFactors: []float64{0.6, 1, 1.5}, SpeedWeights: []float64{1, 2, 1},
			StopShape: 1.5, StopScaleHours: 6,
		},
		Plan: scenario.Plan{Periods: o.Periods, PeriodHours: 2, Effort: eff, SearcherSpeedKmh: 1.5,
			SweepWidth: map[string]float64{"open": 60, "forest": 25, "scrub": 15, "track": 80}},
	}
	if err := s.Validate(); err != nil {
		panic("synth: generated an invalid scenario: " + err.Error())
	}
	return s
}

// Walker is a simulated lost person.
type Walker struct {
	Strategy string
	SpeedKmh float64
	StopAt   float64
	Track    []int // cell index at every 15-minute tick, -1 once off the map
}

// Simulate walks a person for the given number of hours. The strategy is
// drawn from the scenario's prior; speed and stopping time are drawn from
// continuous distributions around the profile.
func Simulate(rng *rand.Rand, s *scenario.Scenario, g *terrain.Grid, hours float64) *Walker {
	p := s.Profile
	u := rng.Float64() * sum(p.Strategies)
	strat := "random"
	acc := 0.0
	for _, k := range scenario.StrategyNames {
		acc += p.Strategies[k]
		if u < acc {
			strat = k
			break
		}
	}
	w := &Walker{Strategy: strat, SpeedKmh: p.SpeedKmh * math.Exp(0.35*rng.NormFloat64())}
	scale := p.StopScaleHours
	if strat == "stay" {
		w.SpeedKmh *= 0.15
		scale *= 0.1
	}
	w.StopAt = scale * math.Pow(-math.Log(1-rng.Float64()), 1/p.StopShape)
	x, y := float64(s.IPP.X)+0.5, float64(s.IPP.Y)+0.5
	x0, y0 := x, y
	th := rng.Float64() * 2 * math.Pi
	const dt = 1.0 / 60
	steps := int(math.Round(hours / dt))
	perTick := int(math.Round(scenario.Tick / dt))
	cell := func(x, y float64) int {
		if x < 0 || y < 0 || x >= float64(g.W) || y >= float64(g.H) {
			return -1
		}
		return int(y)*g.W + int(x)
	}
	w.Track = append(w.Track, cell(x, y))
	off := false
	for k := 1; k <= steps; k++ {
		t := float64(k) * dt
		if !off && t < w.StopAt {
			i := cell(x, y)
			th += 0.5 * rng.NormFloat64()
			switch strat {
			case "route":
				th = steerToTrack(g, i, th)
			case "outward":
				th = blend(th, math.Atan2(y-y0, x-x0), 0.25)
			case "uphill":
				if gx, gy := gradient(g, i); gx != 0 || gy != 0 {
					th = blend(th, math.Atan2(gy, gx), 0.25)
				}
			}
			// Probe at the longest step this walker could take, so a step
			// never jumps over a one-cell creek.
			probe := math.Max(0.3, 1.2*w.SpeedKmh*1000*dt/g.Cell)
			nx, ny := x+math.Cos(th)*probe, y+math.Sin(th)*probe
			j := cell(nx, ny)
			var v float64
			if j < 0 {
				v = terrain.FlatTobler * terrain.CoverFactor[g.Cover[i]]
			} else if g.Pass[j] {
				slope := (g.Elev[j] - g.Elev[i]) / (probe * g.Cell)
				if j == i {
					slope = 0
				}
				if math.Abs(slope) <= terrain.MaxSlope {
					v = terrain.ToblerKmh(slope) * 0.5 * (terrain.CoverFactor[g.Cover[i]] + terrain.CoverFactor[g.Cover[j]])
				}
			}
			if v <= 0 {
				th += math.Pi/2 + rng.Float64()*math.Pi
			} else {
				step := v / terrain.FlatTobler * w.SpeedKmh * 1000 * dt / g.Cell
				x += math.Cos(th) * step
				y += math.Sin(th) * step
				if cell(x, y) < 0 {
					off = true
				}
			}
		}
		if k%perTick == 0 {
			if off {
				w.Track = append(w.Track, -1)
			} else {
				w.Track = append(w.Track, cell(x, y))
			}
		}
	}
	return w
}

// At returns the cell at a time (hours, on the tick grid).
func (w *Walker) At(h float64) int {
	k := int(math.Round(h / scenario.Tick))
	if k >= len(w.Track) {
		k = len(w.Track) - 1
	}
	return w.Track[k]
}

func sum(m map[string]float64) float64 {
	s := 0.0
	for _, v := range m {
		s += v
	}
	return s
}

func blend(a, b, f float64) float64 {
	d := math.Atan2(math.Sin(b-a), math.Cos(b-a))
	return a + f*d
}

func gradient(g *terrain.Grid, i int) (float64, float64) {
	x, y := i%g.W, i/g.W
	at := func(x, y int) float64 {
		x = max(0, min(g.W-1, x))
		y = max(0, min(g.H-1, y))
		return g.Elev[y*g.W+x]
	}
	return at(x+1, y) - at(x-1, y), at(x, y+1) - at(x, y-1)
}

// steerToTrack turns toward the nearest track cell within two cells, or
// along the track when already on it.
func steerToTrack(g *terrain.Grid, i int, th float64) float64 {
	x, y := i%g.W, i/g.W
	best, bd := -1.0, math.Inf(1)
	for dy := -2; dy <= 2; dy++ {
		for dx := -2; dx <= 2; dx++ {
			if dx == 0 && dy == 0 {
				continue
			}
			nx, ny := x+dx, y+dy
			if nx < 0 || ny < 0 || nx >= g.W || ny >= g.H || g.Cover[ny*g.W+nx] != scenario.Track {
				continue
			}
			a := math.Atan2(float64(dy), float64(dx))
			turn := math.Abs(math.Atan2(math.Sin(a-th), math.Cos(a-th)))
			d := math.Hypot(float64(dx), float64(dy)) + 1.5*turn
			if d < bd {
				best, bd = a, d
			}
		}
	}
	if best == -1.0 && math.IsInf(bd, 1) {
		return th
	}
	return blend(th, best, 0.6)
}
