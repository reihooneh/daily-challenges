// Package flight turns the lattice's derivatives into a nonlinear
// longitudinal flight model: Polhamus leading-edge-vortex lift for low
// aspect ratio paper wings, laminar skin friction, a stall blend, a
// steady-glide trim, linearised modes and a Dormand–Prince simulation.
package flight

import (
	"errors"
	"fmt"
	"math"

	"github.com/reihooneh/daily-challenges/creasewing/internal/design"
	"github.com/reihooneh/daily-challenges/creasewing/internal/vlm"
)

const (
	G   = 9.81
	Rho = 1.204   // air at 20 °C, kg/m³
	Nu  = 1.51e-5 // kinematic viscosity, m²/s
)

// Model is everything the equations of motion need.
type Model struct {
	Name     string
	Mass     float64
	Iyy      float64
	XCG      float64
	S, Cbar  float64
	AR       float64
	Elevator float64 // rad, up positive

	CL0, Kp, Kv, CLd, CLq float64
	Cm0, Cmd, Cmq, SM     float64
	AlphaStall            float64 // rad, start of the vortex-breakdown blend
	SpanEff               float64
	Lattice               *vlm.Result
}

// Build runs the lattice for a design and assembles its flight model.
func Build(d *design.Design, opt vlm.Options) (*Model, error) {
	mp := d.Mass()
	if !(mp.Mass > 0) || math.IsNaN(mp.XCG) {
		return nil, errors.New("design has no mass")
	}
	r, err := vlm.Analyze(d, mp.XCG, opt)
	if err != nil {
		return nil, err
	}
	m := &Model{
		Name: d.Name, Mass: mp.Mass, Iyy: mp.Iyy, XCG: mp.XCG,
		S: r.S, Cbar: r.Cbar, AR: r.AR, Elevator: d.Elevator * math.Pi / 180,
		CL0: r.CL0, Kp: r.CLa, CLd: r.CLd, CLq: r.CLq,
		Cm0: r.Cm0, Cmd: r.Cmd, Cmq: r.Cmq, SM: r.StaticMargin,
		SpanEff: r.SpanEff, Lattice: r,
	}
	// Vortex-lift constant: about π for slender sharp-edged wings
	// (Polhamus 1966), fading out by aspect ratio 4 where the flow stays attached.
	m.Kv = math.Pi * clamp((4-r.AR)/3, 0, 1)
	// Vortex breakdown arrives earlier on higher aspect ratio wings.
	m.AlphaStall = (14 + 14*clamp((3-r.AR)/2, 0, 1)) * math.Pi / 180
	// Pitch inertia gets the apparent mass of the air a flat plate drags along
	// (a disc of air on the chord, Brennen 1982). For paper it is not small.
	m.Iyy += Rho * math.Pi / 128 * math.Pow(m.Cbar, 4) * math.Sqrt(m.S*m.AR)
	return m, nil
}

// Coeffs are the aerodynamic coefficients at one flight condition.
type Coeffs struct{ CL, CD, Cm, CN float64 }

// Aero returns coefficients at angle of attack a (rad), nondimensional
// pitch rate qhat = q c̄ / 2V, and airspeed v (for the Reynolds number).
func (m *Model) Aero(a, qhat, v float64) Coeffs {
	sa, ca := math.Sin(a), math.Cos(a)
	// Polhamus suction analogy, as normal force.
	cnPot := m.Kp * sa * ca
	cnVort := m.Kv * sa * math.Abs(sa)
	cnAtt := cnPot + cnVort
	// Past breakdown, blend to a flat plate's normal force.
	cnFlat := 1.9 * sa
	w := smoothstep(m.AlphaStall, m.AlphaStall+12*math.Pi/180, math.Abs(a))
	cnAlpha := (1-w)*cnAtt + w*cnFlat
	cn := cnAlpha + m.CL0 + m.CLd*m.Elevator + m.CLq*qhat
	// Laminar skin friction on both faces plus the folded edges' pressure drag.
	re := math.Max(v*m.Cbar/Nu, 1e3)
	ca0 := 2*1.328/math.Sqrt(re) + 0.006
	cl := cn*ca - ca0*sa
	cd := cn*sa + ca0*ca
	// The vortex and potential loads act at the neutral point; once the
	// flow separates the centre of pressure moves towards mid-chord.
	smEff := m.SM + w*0.15
	cm := m.Cm0 + m.Cmd*m.Elevator + m.Cmq*qhat - cnAlpha*smEff
	return Coeffs{CL: cl, CD: cd, Cm: cm, CN: cn}
}

// State is [x, h, V, γ, θ, q]: ground distance, height, airspeed,
// flight-path angle, pitch attitude and pitch rate.
type State [6]float64

// Deriv is the right-hand side of the longitudinal equations. wind is a
// steady headwind in m/s (it only changes the ground track).
func (m *Model) Deriv(s State, wind float64) State {
	v := math.Max(s[2], 0.05)
	gam, th, q := s[3], s[4], s[5]
	a := wrap(th - gam)
	qhat := q * m.Cbar / (2 * v)
	c := m.Aero(a, qhat, v)
	qd := 0.5 * Rho * v * v
	L, D := qd*m.S*c.CL, qd*m.S*c.CD
	M := qd * m.S * m.Cbar * c.Cm
	return State{
		v*math.Cos(gam) - wind,
		v * math.Sin(gam),
		(-D - m.Mass*G*math.Sin(gam)) / m.Mass,
		(L - m.Mass*G*math.Cos(gam)) / (m.Mass * v),
		q,
		M / m.Iyy,
	}
}

// Trim is a steady straight glide.
type Trim struct {
	Alpha, Gamma, V, CL, CD, LD, Sink float64
}

// ErrNoTrim means no stable glide exists (the plane tumbles or dives).
var ErrNoTrim = errors.New("no stable trimmed glide: move the CG forward or add up elevator")

// FindTrim solves Cm(α) = 0 on the stable branch, then balances lift and drag.
func (m *Model) FindTrim() (Trim, error) {
	v := 6.0
	var t Trim
	for iter := 0; iter < 30; iter++ {
		cm := func(a float64) float64 { return m.Aero(a, 0, v).Cm }
		lo, hi := -0.2, 0.0
		found := false
		for a := -0.2; a < 0.9; a += 0.01 {
			if cm(a) > 0 && cm(a+0.01) <= 0 { // stable crossing: Cm falls through zero
				lo, hi, found = a, a+0.01, true
				break
			}
		}
		if !found {
			return Trim{}, ErrNoTrim
		}
		a := bisect(cm, lo, hi)
		c := m.Aero(a, 0, v)
		if c.CL <= 0.01 {
			return Trim{}, ErrNoTrim
		}
		gam := -math.Atan2(c.CD, c.CL)
		vNew := math.Sqrt(2 * m.Mass * G * math.Cos(gam) / (Rho * m.S * c.CL))
		t = Trim{Alpha: a, Gamma: gam, V: vNew, CL: c.CL, CD: c.CD, LD: c.CL / c.CD, Sink: -vNew * math.Sin(gam)}
		if math.Abs(vNew-v) < 1e-9 {
			break
		}
		v = vNew
	}
	if math.IsNaN(t.V) || t.V > 100 {
		return Trim{}, ErrNoTrim
	}
	return t, nil
}

// TrimState returns the full state of the trimmed glide at height h.
func (t Trim) TrimState(h float64) State {
	return State{0, h, t.V, t.Gamma, t.Gamma + t.Alpha, 0}
}

// bisect finds the root of f on [a, b] given f(a) > 0 ≥ f(b).
func bisect(f func(float64) float64, a, b float64) float64 {
	for i := 0; i < 60; i++ {
		m := 0.5 * (a + b)
		if f(m) > 0 {
			a = m
		} else {
			b = m
		}
	}
	return 0.5 * (a + b)
}

func clamp(x, lo, hi float64) float64 { return math.Max(lo, math.Min(hi, x)) }

func smoothstep(e0, e1, x float64) float64 {
	t := clamp((x-e0)/(e1-e0), 0, 1)
	return t * t * (3 - 2*t)
}

func wrap(a float64) float64 {
	return math.Remainder(a, 2*math.Pi)
}

// String gives a one-line summary.
func (t Trim) String() string {
	return fmt.Sprintf("α %.1f°, glide %.1f°, %.2f m/s, L/D %.2f", t.Alpha*180/math.Pi, t.Gamma*180/math.Pi, t.V, t.LD)
}
