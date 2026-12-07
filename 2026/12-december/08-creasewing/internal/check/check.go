// Package check compares Creasewing's methods with independent references:
// classic formulas, mesh refinement and direct simulation. The same
// functions back the `validate` command and the test suite.
package check

import (
	"math"

	"github.com/reihooneh/daily-challenges/creasewing/internal/design"
	"github.com/reihooneh/daily-challenges/creasewing/internal/flight"
	"github.com/reihooneh/daily-challenges/creasewing/internal/vlm"
)

// LiftSlopeRow compares the lattice with Helmbold's formula on a flat
// rectangular wing.
type LiftSlopeRow struct {
	AR, VLM, Helmbold, RelErr, SpanEff float64
}

// RectWing is a flat, unswept rectangular wing of the given aspect ratio.
func RectWing(ar float64) *design.Design {
	c := 100.0
	return &design.Design{Name: "rect", GSM: 80, SheetMM2: 1e9,
		Surfaces: []design.Surface{{Name: "w", RootChord: c, TipChord: c, Semispan: ar * c / 2, Layers: 1}}}
}

// LiftSlopes runs the comparison for several aspect ratios.
func LiftSlopes(ars []float64, opt vlm.Options) ([]LiftSlopeRow, error) {
	var rows []LiftSlopeRow
	for _, ar := range ars {
		r, err := vlm.Analyze(RectWing(ar), 0.025, opt)
		if err != nil {
			return nil, err
		}
		h := vlm.Helmbold(ar)
		rows = append(rows, LiftSlopeRow{ar, r.CLa, h, (r.CLa - h) / h, r.SpanEff})
	}
	return rows, nil
}

// Convergence is a mesh-refinement study with Richardson extrapolation.
type Convergence struct {
	Spanwise []int
	CLa      []float64
	Extrap   float64 // Richardson estimate of the converged value
	Order    float64 // observed order of convergence
	ErrEst   float64 // estimated error of the default mesh
}

// MeshConvergence solves d on meshes that double in both directions and
// extrapolates (Roache 1998, grid convergence index).
func MeshConvergence(d *design.Design) (Convergence, error) {
	var c Convergence
	xcg := d.Mass().XCG
	for _, m := range []vlm.Options{{Spanwise: 6, Chordwise: 3}, {Spanwise: 12, Chordwise: 6}, {Spanwise: 24, Chordwise: 12}} {
		r, err := vlm.Analyze(d, xcg, m)
		if err != nil {
			return c, err
		}
		c.Spanwise = append(c.Spanwise, m.Spanwise)
		c.CLa = append(c.CLa, r.CLa)
	}
	f1, f2, f3 := c.CLa[2], c.CLa[1], c.CLa[0] // fine, medium, coarse
	ratio := (f3 - f2) / (f2 - f1)
	if ratio > 1 && !math.IsInf(ratio, 0) {
		c.Order = math.Log(ratio) / math.Ln2
		c.Extrap = f1 + (f1-f2)/(math.Pow(2, c.Order)-1)
	} else {
		c.Order = math.NaN()
		c.Extrap = f1
	}
	def, err := vlm.Analyze(d, xcg, vlm.DefaultOptions)
	if err != nil {
		return c, err
	}
	c.ErrEst = math.Abs(def.CLa-c.Extrap) / math.Abs(c.Extrap)
	return c, nil
}

// PhugoidCheck nudges the trimmed glide, flies it with the nonlinear
// simulator and measures the phugoid period from the airspeed's peaks,
// to compare with the eigenvalue.
type PhugoidCheck struct {
	EigenPeriod, SimPeriod, RelErr float64
	Peaks                          int
}

// Phugoid runs the check. ok is false if the glide has no phugoid.
func Phugoid(m *flight.Model) (PhugoidCheck, bool) {
	tr, err := m.FindTrim()
	if err != nil {
		return PhugoidCheck{}, false
	}
	modes, _ := m.Modes(tr)
	var pc PhugoidCheck
	for _, md := range modes {
		if md.Name == "phugoid" {
			pc.EigenPeriod = md.Period
		}
	}
	if pc.EigenPeriod == 0 {
		return pc, false
	}
	s := tr.TrimState(10000) // high enough not to land
	s[2] *= 1.01             // 1% speed kick, small enough to stay linear
	opt := flight.SimOptions{MaxTime: 6 * pc.EigenPeriod, Record: true, MaxSteps: 400000}
	f := m.Simulate(s, opt)
	var peaks []float64
	p := f.Path
	for i := 1; i+1 < len(p); i++ {
		if p[i].V > p[i-1].V && p[i].V >= p[i+1].V && p[i].T > pc.EigenPeriod*0.3 {
			// Parabolic interpolation of the peak time.
			t0, t1, t2 := p[i-1].T, p[i].T, p[i+1].T
			v0, v1, v2 := p[i-1].V, p[i].V, p[i+1].V
			den := (t0 - t1) * (t0 - t2) * (t1 - t2)
			a := (t2*(v1-v0) + t1*(v0-v2) + t0*(v2-v1)) / den
			b := (t2*t2*(v0-v1) + t1*t1*(v2-v0) + t0*t0*(v1-v2)) / den
			tp := t1
			if a < 0 {
				tp = -b / (2 * a)
			}
			if len(peaks) == 0 || tp-peaks[len(peaks)-1] > 0.5*pc.EigenPeriod {
				peaks = append(peaks, tp)
			}
		}
	}
	pc.Peaks = len(peaks)
	if len(peaks) < 2 {
		return pc, false
	}
	pc.SimPeriod = (peaks[len(peaks)-1] - peaks[0]) / float64(len(peaks)-1)
	pc.RelErr = (pc.SimPeriod - pc.EigenPeriod) / pc.EigenPeriod
	return pc, true
}

// StiffGlider is a synthetic model with stiff, well-damped pitch and
// small pitch damping, so the attitude does not lag the flight path: the textbook setting where Lanchester's phugoid
// approximation should hold.
func StiffGlider() *flight.Model {
	m := &flight.Model{Name: "stiff", Mass: 0.6, Iyy: 0.004, S: 0.25, Cbar: 0.15, AR: 8,
		Kp: 4.8, CLd: 0, Cmd: 0, Cmq: -1, SM: 0.3, AlphaStall: 0.5, CL0: 0, Cm0: 0.12}
	return m
}
