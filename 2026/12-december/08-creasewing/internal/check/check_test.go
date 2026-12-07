package check

import (
	"math"
	"testing"

	"github.com/reihooneh/daily-challenges/creasewing/internal/design"
	"github.com/reihooneh/daily-challenges/creasewing/internal/flight"
	"github.com/reihooneh/daily-challenges/creasewing/internal/vlm"
)

func TestPhugoidEigenvalueMatchesNonlinearSimulation(t *testing.T) {
	for _, n := range []string{"dart", "glider", "tailed"} {
		d, err := design.LoadFile("../../examples/" + n + ".plane")
		if err != nil {
			t.Fatal(err)
		}
		m, _ := flight.Build(d, vlm.DefaultOptions)
		pc, ok := Phugoid(m)
		if !ok {
			t.Fatalf("%s: no phugoid measured", n)
		}
		if math.Abs(pc.RelErr) > 0.02 {
			t.Errorf("%s: eigen %.3f s vs simulated %.3f s", n, pc.EigenPeriod, pc.SimPeriod)
		}
	}
}

func TestLanchesterHoldsForTextbookGlider(t *testing.T) {
	m := StiffGlider()
	tr, err := m.FindTrim()
	if err != nil {
		t.Fatal(err)
	}
	modes, _ := m.Modes(tr)
	w, z := flight.Lanchester(tr)
	for _, md := range modes {
		if md.Name == "phugoid" {
			if math.Abs(imag(md.Lambda)-w)/w > 0.05 {
				t.Errorf("ω %.3f vs Lanchester %.3f", imag(md.Lambda), w)
			}
			if md.Zeta < 0.3*z || md.Zeta > 3*z {
				t.Errorf("ζ %.3f vs Lanchester %.3f", md.Zeta, z)
			}
			return
		}
	}
	t.Fatal("no phugoid")
}

func TestMeshConvergenceIsMonotone(t *testing.T) {
	d, _ := design.LoadFile("../../examples/dart.plane")
	c, err := MeshConvergence(d)
	if err != nil {
		t.Fatal(err)
	}
	if !(c.Order > 0.5 && c.Order < 3) {
		t.Errorf("observed order %g", c.Order)
	}
	if c.ErrEst > 0.06 {
		t.Errorf("default mesh error %.1f%%", 100*c.ErrEst)
	}
}

func TestLiftSlopeTable(t *testing.T) {
	rows, err := LiftSlopes([]float64{1, 4}, vlm.DefaultOptions)
	if err != nil || len(rows) != 2 {
		t.Fatal(err)
	}
	for _, r := range rows {
		if math.Abs(r.RelErr) > 0.06 {
			t.Errorf("AR %g off by %.1f%%", r.AR, 100*r.RelErr)
		}
	}
}
