// Package vlm is a vortex lattice method (Katz & Plotkin, "Low-Speed
// Aerodynamics", ch. 12). Each lifting surface is cut into panels; each
// panel carries a horseshoe vortex whose bound leg lies on the panel's
// quarter chord, and the flow is made tangent to the surface at each
// panel's three-quarter-chord control point. Because the problem is linear,
// one LU factorisation serves four right-hand sides: incidence, angle of
// attack, elevator and pitch rate. Out come the stability derivatives a
// flight model needs.
package vlm

import (
	"errors"
	"fmt"
	"math"

	"github.com/reihooneh/daily-challenges/creasewing/internal/design"
	"github.com/reihooneh/daily-challenges/creasewing/internal/linalg"
)

type vec = linalg.Vec3

// Mesh sizes. Limits keep the dense O(n³) solve bounded.
const (
	MaxSpanwise  = 32
	MaxChordwise = 12
	MaxPanels    = 1200
)

// Options controls the lattice.
type Options struct {
	Spanwise  int // panels per half-span
	Chordwise int
}

// DefaultOptions is accurate to about 1% in lift slope for typical darts.
var DefaultOptions = Options{Spanwise: 14, Chordwise: 6}

// Panel is one lattice element.
type Panel struct {
	Surface   int
	Strip     int     // spanwise strip index within the surface (both halves)
	A, B      vec     // bound vortex end points (A has the smaller y)
	Ctrl      vec     // control point
	Normal    vec     // at zero incidence and zero elevator
	CosPhi    float64 // cosine of the local dihedral
	Incidence float64 // geometric incidence, rad
	Elevator  bool
	Area      float64
	Corners   [4]vec // LE-inner, LE-outer, TE-outer, TE-inner (for drawing)
}

// Strip summarises spanwise loading.
type Strip struct {
	Surface int
	Y, DY   float64 // centre and width (m)
	Chord   float64
	Gamma   [4]float64 // summed circulation per basis solution
}

// Result holds the aerodynamic model, nondimensionalised on the main
// (first) surface: S, mean aerodynamic chord and span.
type Result struct {
	Panels []Panel
	Strips []Strip
	Gamma  [4][]float64 // basis solutions: 0 incidence, 1 α, 2 δ, 3 q̂

	S, Cbar, Span, AR float64
	XCG               float64

	CL0, CLa, CLd, CLq float64
	Cm0, Cma, Cmd, Cmq float64
	XNP                float64 // neutral point, m from nose
	StaticMargin       float64 // (xnp − xcg)/c̄
	SpanEff            float64 // Oswald span efficiency from the Trefftz plane
}

// Analyze builds the lattice for d and solves it for the given CG.
func Analyze(d *design.Design, xcg float64, opt Options) (*Result, error) {
	if opt.Spanwise < 2 || opt.Spanwise > MaxSpanwise || opt.Chordwise < 1 || opt.Chordwise > MaxChordwise {
		return nil, fmt.Errorf("vlm: mesh must be 2..%d spanwise and 1..%d chordwise", MaxSpanwise, MaxChordwise)
	}
	if len(d.Surfaces) == 0 {
		return nil, errors.New("vlm: no surfaces")
	}
	if 2*opt.Spanwise*opt.Chordwise*len(d.Surfaces) > MaxPanels {
		return nil, fmt.Errorf("vlm: more than %d panels", MaxPanels)
	}
	r := &Result{XCG: xcg}
	main := d.Surfaces[0]
	r.S = 2 * main.Area() * 1e-6
	r.Span = 2 * main.Semispan * 1e-3
	r.AR = r.Span * r.Span / r.S
	lam := main.TipChord / main.RootChord
	r.Cbar = 2.0 / 3.0 * main.RootChord * 1e-3 * (1 + lam + lam*lam) / (1 + lam)

	for si, s := range d.Surfaces {
		r.Panels, r.Strips = mesh(si, s, opt, r.Panels, r.Strips)
	}
	n := len(r.Panels)
	far := 200 * (r.Span + r.Cbar)
	aic := make([]float64, n*n)
	for i, pi := range r.Panels {
		for j, pj := range r.Panels {
			aic[i*n+j] = horseshoe(pi.Ctrl, pj.A, pj.B, far).Dot(pi.Normal)
		}
	}
	lu, err := linalg.Factor(aic, n)
	if err != nil {
		return nil, fmt.Errorf("vlm: %w (overlapping surfaces?)", err)
	}
	rhs := make([][]float64, 4)
	for k := range rhs {
		rhs[k] = make([]float64, n)
	}
	for i, p := range r.Panels {
		rhs[0][i] = -p.Incidence
		rhs[1][i] = -p.CosPhi
		if p.Elevator {
			rhs[2][i] = 1 // up elevator lowers local incidence
		}
		rhs[3][i] = -(p.Ctrl.X - xcg) * p.CosPhi * 2 / r.Cbar
	}
	for k := 0; k < 4; k++ {
		r.Gamma[k] = lu.Solve(rhs[k])
	}
	cl := func(k int) (cL, cM float64) {
		for i, p := range r.Panels {
			fz := r.Gamma[k][i] * (p.B.Y - p.A.Y)
			cL += fz
			cM += fz * (xcg - 0.5*(p.A.X+p.B.X))
		}
		return cL / (0.5 * r.S), cM / (0.5 * r.S * r.Cbar)
	}
	r.CL0, r.Cm0 = cl(0)
	r.CLa, r.Cma = cl(1)
	r.CLd, r.Cmd = cl(2)
	r.CLq, r.Cmq = cl(3)
	if r.CLa <= 0 {
		return nil, errors.New("vlm: non-positive lift slope (check the geometry)")
	}
	r.XNP = xcg - r.Cma*r.Cbar/r.CLa
	r.StaticMargin = (r.XNP - xcg) / r.Cbar

	for i, p := range r.Panels {
		st := &r.Strips[p.Strip]
		for k := 0; k < 4; k++ {
			st.Gamma[k] += r.Gamma[k][i]
		}
	}
	r.SpanEff = r.trefftz()
	return r, nil
}

// trefftz computes the span efficiency of the main surface. Its spanwise
// circulation is fitted with Glauert's odd sine series
// Γ(θ) = Σ A_n sin nθ, y = −(b/2) cos θ, by least squares; then
// e = 1/(1+δ) with δ = Σ_{n>1} n (A_n/A_1)² (Anderson, "Fundamentals of
// Aerodynamics", §5.3). The fit smooths the lattice's step-wise loading.
func (r *Result) trefftz() float64 {
	const nTerms = 8 // n = 1, 3, …, 15
	var ys, gs []float64
	half := r.Span / 2
	for _, s := range r.Strips {
		if s.Surface == 0 {
			ys = append(ys, s.Y)
			gs = append(gs, s.Gamma[1])
		}
	}
	m := nTerms
	if len(ys) < 2*m {
		m = len(ys) / 2
	}
	if m < 1 {
		return math.NaN()
	}
	ata := make([]float64, m*m)
	atb := make([]float64, m)
	for i, y := range ys {
		th := math.Acos(math.Max(-1, math.Min(1, -y/half)))
		basis := make([]float64, m)
		for k := 0; k < m; k++ {
			basis[k] = math.Sin(float64(2*k+1) * th)
		}
		for a := 0; a < m; a++ {
			atb[a] += basis[a] * gs[i]
			for b := 0; b < m; b++ {
				ata[a*m+b] += basis[a] * basis[b]
			}
		}
	}
	lu, err := linalg.Factor(ata, m)
	if err != nil {
		return math.NaN()
	}
	coef := lu.Solve(atb)
	if coef[0] == 0 {
		return math.NaN()
	}
	delta := 0.0
	for k := 1; k < m; k++ {
		q := coef[k] / coef[0]
		delta += float64(2*k+1) * q * q
	}
	return 1 / (1 + delta)
}

// mesh appends the panels of one surface (both halves) with cosine spanwise spacing.
func mesh(si int, s design.Surface, opt Options, ps []Panel, strips []Strip) ([]Panel, []Strip) {
	mm := 1e-3
	phi := s.Dihedral * math.Pi / 180
	inc := s.Incidence * math.Pi / 180
	ns, nc := opt.Spanwise, opt.Chordwise
	eta := make([]float64, ns+1)
	for i := range eta {
		eta[i] = 0.5 * (1 - math.Cos(math.Pi*float64(i)/float64(ns))) // root→tip, dense at tip
	}
	at := func(e, xi float64, side float64) vec {
		le := s.RootLE + (s.TipLE-s.RootLE)*e
		c := s.RootChord + (s.TipChord-s.RootChord)*e
		y := side * e * s.Semispan
		return vec{X: (le + xi*c) * mm, Y: y * mm, Z: (s.Z + e*s.Semispan*math.Tan(phi)) * mm}
	}
	for _, side := range []float64{-1, 1} {
		for j := 0; j < ns; j++ {
			e0, e1 := eta[j], eta[j+1]
			strip := len(strips)
			ym := side * 0.5 * (e0 + e1) * s.Semispan * mm
			cm := (s.RootChord + (s.TipChord-s.RootChord)*0.5*(e0+e1)) * mm
			strips = append(strips, Strip{Surface: si, Y: ym, DY: (e1 - e0) * s.Semispan * mm, Chord: cm})
			ny := -math.Sin(phi) * side
			nrm := vec{X: math.Sin(inc), Y: ny * math.Cos(inc), Z: math.Cos(phi) * math.Cos(inc)}
			for k := 0; k < nc; k++ {
				x0, x1 := float64(k)/float64(nc), float64(k+1)/float64(nc)
				// inner/outer by |y|: e0 inner, e1 outer.
				li, lo := at(e0, x0, side), at(e1, x0, side)
				to, ti := at(e1, x1, side), at(e0, x1, side)
				qi := li.Add(ti.Sub(li).Scale(0.25))
				qo := lo.Add(to.Sub(lo).Scale(0.25))
				ci := li.Add(ti.Sub(li).Scale(0.75))
				co := lo.Add(to.Sub(lo).Scale(0.75))
				a, b := qi, qo
				if side < 0 {
					a, b = qo, qi // keep A at the smaller y so that B.Y − A.Y > 0
				}
				p := Panel{
					Surface: si, Strip: strip, A: a, B: b,
					Ctrl:      ci.Add(co).Scale(0.5),
					Normal:    nrm,
					CosPhi:    math.Cos(phi),
					Incidence: inc,
					Elevator:  s.ElevatorFrac > 0 && 0.5*(x0+x1) > 1-s.ElevatorFrac,
					Area:      0.5 * (ti.Sub(li).Norm() + to.Sub(lo).Norm()) * (e1 - e0) * s.Semispan * mm,
					Corners:   [4]vec{li, lo, to, ti},
				}
				ps = append(ps, p)
			}
		}
	}
	return ps, strips
}

// segment is the Biot–Savart velocity of a unit-strength straight vortex
// from p1 to p2 at point p, with a small viscous-core cut-off.
func segment(p, p1, p2 vec) vec {
	r1, r2 := p.Sub(p1), p.Sub(p2)
	r0 := p2.Sub(p1)
	c := r1.Cross(r2)
	c2 := c.Dot(c)
	n1, n2 := r1.Norm(), r2.Norm()
	core := 1e-10 * (r0.Dot(r0) + 1e-12)
	if c2 < core || n1 < 1e-12 || n2 < 1e-12 {
		return vec{}
	}
	k := r0.Dot(r1.Scale(1/n1).Sub(r2.Scale(1/n2))) / (4 * math.Pi * c2)
	return c.Scale(k)
}

// horseshoe is the velocity at p of a unit horseshoe: from far downstream to
// A, across to B, and back downstream. Trailing legs run along +x.
func horseshoe(p, a, b vec, far float64) vec {
	fa := vec{X: a.X + far, Y: a.Y, Z: a.Z}
	fb := vec{X: b.X + far, Y: b.Y, Z: b.Z}
	return segment(p, fa, a).Add(segment(p, a, b)).Add(segment(p, b, fb))
}

// Helmbold is the classic lift-slope estimate for an unswept wing of aspect
// ratio ar (per radian); used as a reference in tests and in `validate`.
func Helmbold(ar float64) float64 {
	return 2 * math.Pi * ar / (2 + math.Sqrt(ar*ar+4))
}
