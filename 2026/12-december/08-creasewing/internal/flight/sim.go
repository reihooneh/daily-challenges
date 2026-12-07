package flight

import (
	"math"
	"math/cmplx"
	"sort"

	"github.com/reihooneh/daily-challenges/creasewing/internal/linalg"
)

// Mode is one dynamic mode of the linearised glide.
type Mode struct {
	Name     string
	Lambda   complex128
	Omega    float64 // natural frequency, rad/s
	Zeta     float64 // damping ratio (negative: divergent)
	Period   float64 // s, 0 for a real root
	HalfTime float64 // time to halve (or double, if negative)
}

// Modes linearises the dynamics about the trim with central differences
// and returns its eigenvalues, labelled phugoid and short period.
func (m *Model) Modes(t Trim) ([]Mode, [16]float64) {
	x0 := t.TrimState(10)
	idx := [4]int{2, 3, 4, 5} // V, γ, θ, q
	var jac [16]float64
	for j, sj := range idx {
		h := 1e-6 * math.Max(1, math.Abs(x0[sj]))
		xp, xm := x0, x0
		xp[sj] += h
		xm[sj] -= h
		fp, fm := m.Deriv(xp, 0), m.Deriv(xm, 0)
		for i, si := range idx {
			jac[i*4+j] = (fp[si] - fm[si]) / (2 * h)
		}
	}
	ev := linalg.Eigenvalues(jac[:], 4)
	sort.Slice(ev, func(a, b int) bool { return cmplx.Abs(ev[a]) < cmplx.Abs(ev[b]) })
	modes := make([]Mode, 0, 4)
	for i := 0; i < len(ev); i++ {
		l := ev[i]
		if imag(l) < 0 {
			continue // report each complex pair once
		}
		md := Mode{Lambda: l, Omega: cmplx.Abs(l)}
		if md.Omega > 0 {
			md.Zeta = -real(l) / md.Omega
		}
		if imag(l) > 0 {
			md.Period = 2 * math.Pi / imag(l)
		}
		if real(l) != 0 {
			md.HalfTime = -math.Ln2 / real(l)
		}
		modes = append(modes, md)
	}
	// The slowest oscillatory pair is the phugoid, the fastest the short period.
	var osc []int
	for i, md := range modes {
		if md.Period > 0 {
			osc = append(osc, i)
		}
	}
	for i := range modes {
		modes[i].Name = "pitch subsidence"
		if modes[i].Lambda == 0 {
			modes[i].Name = "neutral"
		}
	}
	if len(osc) >= 1 {
		modes[osc[0]].Name = "phugoid"
	}
	if len(osc) >= 2 {
		modes[osc[len(osc)-1]].Name = "short period"
	}
	return modes, jac
}

// Lanchester is the classic phugoid approximation: ω = √2 g/V and
// ζ = 1/(√2 L/D) (Lanchester 1908; Etkin & Reid §6.3).
func Lanchester(t Trim) (omega, zeta float64) {
	return math.Sqrt2 * G / t.V, 1 / (math.Sqrt2 * t.LD)
}

// Sample is one recorded point of a flight.
type Sample struct {
	T, X, H, V, Gamma, Theta, Alpha float64
}

// Flight is the outcome of one throw.
type Flight struct {
	Path      []Sample
	Distance  float64 // ground distance at touchdown, m
	Time      float64 // s aloft
	MaxHeight float64
	Stalls    int  // times the wing went past vortex breakdown
	Loop      bool // pitched through more than 180°
	Diverged  bool // numerical trouble: reported, not hidden
}

// SimOptions bounds a simulation.
type SimOptions struct {
	MaxTime  float64 // s
	Wind     float64 // headwind, m/s
	Record   bool
	MaxSteps int
}

// DefaultSim keeps a throw under a minute of simulated time.
var DefaultSim = SimOptions{MaxTime: 60, Record: true, MaxSteps: 200000}

// Dormand–Prince 5(4) tableau.
var (
	dpC = [7]float64{0, 1.0 / 5, 3.0 / 10, 4.0 / 5, 8.0 / 9, 1, 1}
	dpA = [7][6]float64{
		{},
		{1.0 / 5},
		{3.0 / 40, 9.0 / 40},
		{44.0 / 45, -56.0 / 15, 32.0 / 9},
		{19372.0 / 6561, -25360.0 / 2187, 64448.0 / 6561, -212.0 / 729},
		{9017.0 / 3168, -355.0 / 33, 46732.0 / 5247, 49.0 / 176, -5103.0 / 18656},
		{35.0 / 384, 0, 500.0 / 1113, 125.0 / 192, -2187.0 / 6784, 11.0 / 84},
	}
	dpB5 = [7]float64{35.0 / 384, 0, 500.0 / 1113, 125.0 / 192, -2187.0 / 6784, 11.0 / 84, 0}
	dpB4 = [7]float64{5179.0 / 57600, 0, 7571.0 / 16695, 393.0 / 640, -92097.0 / 339200, 187.0 / 2100, 1.0 / 40}
)

// Simulate flies from s0 until the plane touches the ground, using the
// adaptive Dormand–Prince 5(4) method with error control (Hairer, Nørsett
// & Wanner, "Solving ODEs I", §II.4). Touchdown is located by linear
// interpolation inside the last step.
func (m *Model) Simulate(s0 State, opt SimOptions) Flight {
	var f Flight
	s := s0
	t, h := 0.0, 1e-3
	const rtol, atol = 1e-7, 1e-9
	theta0 := s0[4]
	f.MaxHeight = s0[1]
	wasStalled := false
	rec := func(t float64, s State) {
		if opt.Record {
			f.Path = append(f.Path, Sample{t, s[0], s[1], s[2], s[3], s[4], wrap(s[4] - s[3])})
		}
	}
	rec(t, s)
	var k [7]State
	for steps := 0; t < opt.MaxTime; steps++ {
		if steps >= opt.MaxSteps {
			f.Diverged = true
			break
		}
		h = math.Min(h, opt.MaxTime-t)
		k[0] = m.Deriv(s, opt.Wind)
		for i := 1; i < 7; i++ {
			var y State
			for j := range y {
				acc := 0.0
				for l := 0; l < i; l++ {
					acc += dpA[i][l] * k[l][j]
				}
				y[j] = s[j] + h*acc
			}
			k[i] = m.Deriv(y, opt.Wind)
		}
		var y5 State
		errN := 0.0
		for j := range y5 {
			d5, d4 := 0.0, 0.0
			for i := 0; i < 7; i++ {
				d5 += dpB5[i] * k[i][j]
				d4 += dpB4[i] * k[i][j]
			}
			y5[j] = s[j] + h*d5
			sc := atol + rtol*math.Max(math.Abs(s[j]), math.Abs(y5[j]))
			e := h * (d5 - d4) / sc
			errN += e * e
		}
		errN = math.Sqrt(errN / 6)
		if math.IsNaN(errN) || math.IsInf(errN, 0) {
			f.Diverged = true
			break
		}
		if errN > 1 {
			h *= math.Max(0.2, 0.9*math.Pow(errN, -0.2))
			if h < 1e-9 {
				f.Diverged = true
				break
			}
			continue
		}
		if y5[1] <= 0 { // touchdown inside this step
			frac := s[1] / (s[1] - y5[1])
			var yt State
			for j := range yt {
				yt[j] = s[j] + frac*(y5[j]-s[j])
			}
			yt[1] = 0
			t += frac * h
			s = yt
			rec(t, s)
			break
		}
		t += h
		s = y5
		rec(t, s)
		f.MaxHeight = math.Max(f.MaxHeight, s[1])
		stalled := math.Abs(wrap(s[4]-s[3])) > m.AlphaStall+0.1
		if stalled && !wasStalled {
			f.Stalls++
		}
		wasStalled = stalled
		if math.Abs(s[4]-theta0) > math.Pi {
			f.Loop = true
		}
		if s[2] > 200 || s[2] < 0 {
			f.Diverged = true
			break
		}
		h *= math.Min(5, 0.9*math.Pow(math.Max(errN, 1e-10), -0.2))
		h = math.Min(h, 0.05)
	}
	f.Distance, f.Time = s[0], t
	return f
}

// LaunchState converts launch parameters (degrees, m/s, m) to a state.
func LaunchState(speed, angleDeg, aoaDeg, height, pitchRateDeg float64) State {
	g := angleDeg * math.Pi / 180
	return State{0, height, speed, g, g + aoaDeg*math.Pi/180, pitchRateDeg * math.Pi / 180}
}
