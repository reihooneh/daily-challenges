// Package montecarlo throws a design many times with human-sized launch
// errors. Draws come from Latin hypercube sampling pushed through the
// inverse normal CDF (Acklam's algorithm), which spreads a small sample
// evenly over each input's range; results carry bootstrap confidence
// intervals so a small sample says how sure it is.
package montecarlo

import (
	"errors"
	"math"
	"math/rand/v2"
	"sort"

	"github.com/reihooneh/daily-challenges/creasewing/internal/flight"
)

// MaxThrows bounds the work one call can ask for.
const MaxThrows = 20000

// Spread is the standard deviation of each launch error.
type Spread struct {
	Speed     float64 // fraction of the nominal speed
	Angle     float64 // deg
	AoA       float64 // deg
	PitchRate float64 // deg/s
	Wind      float64 // m/s headwind gust held for the flight
	Height    float64 // m
}

// HumanThrow is a typical hand launch, measured loosely from slow-motion video.
var HumanThrow = Spread{Speed: 0.10, Angle: 4, AoA: 3, PitchRate: 60, Wind: 0.3, Height: 0.05}

// Nominal launch.
type Nominal struct{ Speed, Angle, AoA, Height, PitchRate float64 }

// Draws are standard normal deviates, one row of six per throw. Keeping
// them fixed gives "common random numbers": two designs compared on the
// same draws differ only because the designs differ.
type Draws [][6]float64

// LatinHypercube returns n stratified normal draws (McKay, Beckman &
// Conover 1979). Plain=true gives independent draws instead, for comparison.
func LatinHypercube(n int, seed uint64, plain bool) (Draws, error) {
	if n < 1 || n > MaxThrows {
		return nil, errors.New("montecarlo: throw count must be 1..20000")
	}
	rng := rand.New(rand.NewPCG(seed, seed^0x9e3779b97f4a7c15))
	d := make(Draws, n)
	for dim := 0; dim < 6; dim++ {
		perm := rng.Perm(n)
		for i := 0; i < n; i++ {
			var u float64
			if plain {
				u = rng.Float64()
			} else {
				u = (float64(perm[i]) + rng.Float64()) / float64(n)
			}
			u = math.Min(math.Max(u, 1e-12), 1-1e-12)
			d[i][dim] = NormInv(u)
		}
	}
	return d, nil
}

// Summary describes a batch of throws.
type Summary struct {
	N                   int
	Distances, Times    []float64 // sorted
	Mean, Std           float64
	P10, Median, P90    float64
	MedianLo, MedianHi  float64 // 95% bootstrap interval for the median
	MeanTime            float64
	StallRate, LoopRate float64
	DivergedRate        float64
	Flights             []flight.Flight // only if recording was asked for
}

// Run flies every draw. keep>0 records that many full trajectories.
func Run(m *flight.Model, nom Nominal, sp Spread, d Draws, keep int, seed uint64) Summary {
	s := Summary{N: len(d)}
	opt := flight.DefaultSim
	for i, z := range d {
		speed := math.Max(0.5, nom.Speed*(1+sp.Speed*z[0]))
		st := flight.LaunchState(speed, nom.Angle+sp.Angle*z[1], nom.AoA+sp.AoA*z[2],
			math.Max(0.05, nom.Height+sp.Height*z[5]), nom.PitchRate+sp.PitchRate*z[3])
		opt.Wind = sp.Wind * z[4]
		opt.Record = i < keep
		f := m.Simulate(st, opt)
		s.Distances = append(s.Distances, f.Distance)
		s.Times = append(s.Times, f.Time)
		s.MeanTime += f.Time
		if f.Stalls > 0 {
			s.StallRate++
		}
		if f.Loop {
			s.LoopRate++
		}
		if f.Diverged {
			s.DivergedRate++
		}
		if opt.Record {
			s.Flights = append(s.Flights, f)
		}
	}
	n := float64(len(d))
	s.MeanTime /= n
	s.StallRate /= n
	s.LoopRate /= n
	s.DivergedRate /= n
	s.Mean, s.Std = meanStd(s.Distances)
	sorted := append([]float64(nil), s.Distances...)
	sort.Float64s(sorted)
	s.P10, s.Median, s.P90 = Quantile(sorted, 0.1), Quantile(sorted, 0.5), Quantile(sorted, 0.9)
	s.MedianLo, s.MedianHi = BootstrapMedian(s.Distances, 400, seed)
	s.Distances = sorted
	sort.Float64s(s.Times)
	return s
}

// BootstrapMedian gives a 95% percentile-bootstrap interval for the median (Efron 1979).
func BootstrapMedian(x []float64, reps int, seed uint64) (lo, hi float64) {
	if len(x) == 0 {
		return math.NaN(), math.NaN()
	}
	rng := rand.New(rand.NewPCG(seed+1, 7))
	meds := make([]float64, reps)
	buf := make([]float64, len(x))
	for r := range meds {
		for i := range buf {
			buf[i] = x[rng.IntN(len(x))]
		}
		sort.Float64s(buf)
		meds[r] = Quantile(buf, 0.5)
	}
	sort.Float64s(meds)
	return Quantile(meds, 0.025), Quantile(meds, 0.975)
}

// Quantile of sorted data with linear interpolation.
func Quantile(sorted []float64, p float64) float64 {
	if len(sorted) == 0 {
		return math.NaN()
	}
	pos := p * float64(len(sorted)-1)
	i := int(pos)
	if i >= len(sorted)-1 {
		return sorted[len(sorted)-1]
	}
	f := pos - float64(i)
	return sorted[i]*(1-f) + sorted[i+1]*f
}

func meanStd(x []float64) (float64, float64) {
	m := 0.0
	for _, v := range x {
		m += v
	}
	m /= float64(len(x))
	s := 0.0
	for _, v := range x {
		s += (v - m) * (v - m)
	}
	if len(x) > 1 {
		s /= float64(len(x) - 1)
	}
	return m, math.Sqrt(s)
}

// NormInv is the inverse standard normal CDF by Acklam's rational
// approximation (relative error < 1.15e-9) with one Halley refinement.
func NormInv(p float64) float64 {
	if p <= 0 {
		return math.Inf(-1)
	}
	if p >= 1 {
		return math.Inf(1)
	}
	a := [6]float64{-3.969683028665376e+01, 2.209460984245205e+02, -2.759285104469687e+02, 1.383577518672690e+02, -3.066479806614716e+01, 2.506628277459239e+00}
	b := [5]float64{-5.447609879822406e+01, 1.615858368580409e+02, -1.556989798598866e+02, 6.680131188771972e+01, -1.328068155288572e+01}
	c := [6]float64{-7.784894002430293e-03, -3.223964580411365e-01, -2.400758277161838e+00, -2.549732539343734e+00, 4.374664141464968e+00, 2.938163982698783e+00}
	dd := [4]float64{7.784695709041462e-03, 3.224671290700398e-01, 2.445134137142996e+00, 3.754408661907416e+00}
	const plow = 0.02425
	var x float64
	switch {
	case p < plow:
		q := math.Sqrt(-2 * math.Log(p))
		x = (((((c[0]*q+c[1])*q+c[2])*q+c[3])*q+c[4])*q + c[5]) / ((((dd[0]*q+dd[1])*q+dd[2])*q+dd[3])*q + 1)
	case p <= 1-plow:
		q := p - 0.5
		r := q * q
		x = (((((a[0]*r+a[1])*r+a[2])*r+a[3])*r+a[4])*r + a[5]) * q / (((((b[0]*r+b[1])*r+b[2])*r+b[3])*r+b[4])*r + 1)
	default:
		q := math.Sqrt(-2 * math.Log(1-p))
		x = -(((((c[0]*q+c[1])*q+c[2])*q+c[3])*q+c[4])*q + c[5]) / ((((dd[0]*q+dd[1])*q+dd[2])*q+dd[3])*q + 1)
	}
	e := 0.5*math.Erfc(-x/math.Sqrt2) - p
	u := e * math.Sqrt(2*math.Pi) * math.Exp(x*x/2)
	return x - u/(1+x*u/2)
}
