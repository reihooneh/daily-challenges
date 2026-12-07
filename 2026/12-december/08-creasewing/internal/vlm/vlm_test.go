package vlm

import (
	"math"
	"testing"

	"github.com/reihooneh/daily-challenges/creasewing/internal/design"
)

func rect(ar float64) *design.Design {
	return &design.Design{Surfaces: []design.Surface{{RootChord: 100, TipChord: 100, Semispan: ar * 50, Layers: 1}}}
}

func TestLiftSlopeMatchesHelmbold(t *testing.T) {
	for _, ar := range []float64{0.5, 1, 2, 4, 8} {
		r, err := Analyze(rect(ar), 0.025, Options{20, 8})
		if err != nil {
			t.Fatal(err)
		}
		if rel := math.Abs(r.CLa-Helmbold(ar)) / Helmbold(ar); rel > 0.06 {
			t.Errorf("AR %g: CLα %.3f vs Helmbold %.3f (%.1f%%)", ar, r.CLa, Helmbold(ar), 100*rel)
		}
	}
}

func TestSlenderWingTheory(t *testing.T) {
	// Jones' slender-wing theory: CLα → π AR / 2 as AR → 0.
	r, err := Analyze(rect(0.2), 0.025, Options{16, 8})
	if err != nil {
		t.Fatal(err)
	}
	if want := math.Pi * 0.2 / 2; math.Abs(r.CLa-want)/want > 0.08 {
		t.Errorf("AR 0.2: CLα %.4f vs slender theory %.4f", r.CLa, want)
	}
}

func TestSpanEfficiency(t *testing.T) {
	// Rectangular AR 8: lifting-line theory gives e ≈ 0.95; a taper of
	// about 0.4 is close to elliptic, e > 0.98 (Anderson fig. 5.18).
	r, _ := Analyze(rect(8), 0.025, Options{24, 6})
	if r.SpanEff < 0.92 || r.SpanEff > 0.97 {
		t.Errorf("rectangular e = %.3f", r.SpanEff)
	}
	tap := &design.Design{Surfaces: []design.Surface{{RootChord: 140, TipChord: 56, Semispan: 392, Layers: 1}}}
	r2, _ := Analyze(tap, 0.05, Options{24, 6})
	if r2.SpanEff < 0.98 || r2.SpanEff > 1.0001 {
		t.Errorf("tapered e = %.3f", r2.SpanEff)
	}
}

func TestSymmetryAndLinearity(t *testing.T) {
	d := &design.Design{Surfaces: []design.Surface{{RootChord: 200, TipLE: 150, TipChord: 50, Semispan: 72, Dihedral: 6, Layers: 1, ElevatorFrac: 0.2}}}
	r, err := Analyze(d, 0.09, DefaultOptions)
	if err != nil {
		t.Fatal(err)
	}
	half := len(r.Panels) / 2
	for k := 0; k < 4; k++ {
		for i := 0; i < half; i++ {
			// Left half is laid out in the same strip/chord order as the right.
			a, b := r.Gamma[k][i], r.Gamma[k][i+half]
			if math.Abs(a-b) > 1e-9*(1+math.Abs(a)) {
				t.Fatalf("basis %d panel %d: %g vs %g", k, i, a, b)
			}
		}
	}
	if r.CLd >= 0 || r.Cmd <= 0 {
		t.Errorf("up elevator must lose lift and pitch the nose up: CLδ %g Cmδ %g", r.CLd, r.Cmd)
	}
	if r.Cmq >= 0 {
		t.Errorf("pitch damping must be negative, got %g", r.Cmq)
	}
}

func TestNeutralPointDoesNotDependOnCG(t *testing.T) {
	d := &design.Design{Surfaces: []design.Surface{{RootChord: 200, TipLE: 150, TipChord: 50, Semispan: 72, Layers: 1}}}
	a, _ := Analyze(d, 0.05, DefaultOptions)
	b, _ := Analyze(d, 0.12, DefaultOptions)
	if math.Abs(a.XNP-b.XNP) > 1e-9 {
		t.Errorf("neutral point moved with the CG: %g vs %g", a.XNP, b.XNP)
	}
	if math.Abs(a.CLa-b.CLa) > 1e-12 {
		t.Error("lift slope depends on CG")
	}
	if a.StaticMargin <= b.StaticMargin {
		t.Error("moving the CG back must reduce the static margin")
	}
}

func TestUnsweptNeutralPointNearQuarterChord(t *testing.T) {
	r, _ := Analyze(rect(6), 0.0, Options{16, 8})
	if r.XNP < 0.022 || r.XNP > 0.028 {
		t.Errorf("neutral point at %.4f m, expected near 0.025 (quarter chord)", r.XNP)
	}
}

func TestTailAddsStability(t *testing.T) {
	wing := design.Surface{RootLE: 40, RootChord: 70, TipChord: 50, TipLE: 55, Semispan: 120, Layers: 1}
	tail := design.Surface{RootLE: 190, RootChord: 45, TipChord: 30, TipLE: 205, Semispan: 55, Z: 8, Layers: 1}
	a, _ := Analyze(&design.Design{Surfaces: []design.Surface{wing}}, 0.07, DefaultOptions)
	b, _ := Analyze(&design.Design{Surfaces: []design.Surface{wing, tail}}, 0.07, DefaultOptions)
	if b.XNP <= a.XNP+0.01 {
		t.Errorf("tail should move the neutral point well back: %.3f → %.3f", a.XNP, b.XNP)
	}
	if b.Cmq >= a.Cmq {
		t.Error("tail should add pitch damping")
	}
}

func TestMeshLimits(t *testing.T) {
	d := rect(2)
	for _, o := range []Options{{1, 4}, {33, 4}, {8, 0}, {8, 13}} {
		if _, err := Analyze(d, 0, o); err == nil {
			t.Errorf("mesh %+v accepted", o)
		}
	}
	four := &design.Design{Surfaces: make([]design.Surface, 4)}
	for i := range four.Surfaces {
		four.Surfaces[i] = design.Surface{RootLE: float64(i) * 300, RootChord: 100, TipChord: 100, Semispan: 100}
	}
	if _, err := Analyze(four, 0, Options{32, 12}); err == nil {
		t.Error("panel cap not enforced")
	}
	if _, err := Analyze(&design.Design{}, 0, DefaultOptions); err == nil {
		t.Error("empty design accepted")
	}
}

func TestCoincidentSurfacesAreRejected(t *testing.T) {
	s := design.Surface{RootChord: 100, TipChord: 100, Semispan: 100}
	if _, err := Analyze(&design.Design{Surfaces: []design.Surface{s, s}}, 0, DefaultOptions); err == nil {
		t.Error("two identical surfaces on top of each other should be singular")
	}
}

func BenchmarkAnalyzeDefault(b *testing.B) {
	d := &design.Design{Surfaces: []design.Surface{{RootChord: 200, TipLE: 150, TipChord: 50, Semispan: 72, Layers: 1}}}
	for i := 0; i < b.N; i++ {
		Analyze(d, 0.09, DefaultOptions)
	}
}
