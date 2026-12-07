package flight

import (
	"errors"
	"math"
	"testing"

	"github.com/reihooneh/daily-challenges/creasewing/internal/design"
	"github.com/reihooneh/daily-challenges/creasewing/internal/vlm"
)

func load(t *testing.T, name string) (*design.Design, *Model) {
	t.Helper()
	d, err := design.LoadFile("../../examples/" + name + ".plane")
	if err != nil {
		t.Fatal(err)
	}
	m, err := Build(d, vlm.DefaultOptions)
	if err != nil {
		t.Fatal(err)
	}
	return d, m
}

func TestTrimIsAnEquilibrium(t *testing.T) {
	for _, n := range []string{"dart", "glider", "tailed"} {
		_, m := load(t, n)
		tr, err := m.FindTrim()
		if err != nil {
			t.Fatalf("%s: %v", n, err)
		}
		d := m.Deriv(tr.TrimState(5), 0)
		if math.Abs(d[2]) > 1e-6 || math.Abs(d[3]) > 1e-6 || math.Abs(d[5]) > 1e-4 {
			t.Errorf("%s: trim residuals V̇ %g γ̇ %g q̇ %g", n, d[2], d[3], d[5])
		}
		if tr.LD < 2 || tr.LD > 10 || tr.V < 1 || tr.V > 10 {
			t.Errorf("%s: implausible paper glide %v", n, tr)
		}
	}
}

func TestUnstableDesignHasNoTrim(t *testing.T) {
	d, _ := load(t, "dart")
	d.Masses = nil // no nose folds: CG far behind the neutral point
	d.Elevator = 0
	m, err := Build(d, vlm.DefaultOptions)
	if err != nil {
		t.Fatal(err)
	}
	if m.SM >= 0 {
		t.Fatalf("expected negative margin, got %g", m.SM)
	}
	if _, err := m.FindTrim(); !errors.Is(err, ErrNoTrim) {
		t.Errorf("tail-heavy dart trimmed: %v", err)
	}
}

// Brute-force reference for the adaptive integrator: classic RK4 with a
// tiny fixed step must land in the same place.
func TestDormandPrinceMatchesFineRK4(t *testing.T) {
	d, m := load(t, "glider")
	l := d.Launch
	s0 := LaunchState(l.Speed, l.Angle, l.AoA, l.Height, l.PitchRate)
	got := m.Simulate(s0, DefaultSim)
	s, h, tm := s0, 2e-5, 0.0
	for s[1] > 0 && tm < 60 {
		prev := s
		k1 := m.Deriv(s, 0)
		k2 := m.Deriv(axpy(s, k1, h/2), 0)
		k3 := m.Deriv(axpy(s, k2, h/2), 0)
		k4 := m.Deriv(axpy(s, k3, h), 0)
		for i := range s {
			s[i] += h / 6 * (k1[i] + 2*k2[i] + 2*k3[i] + k4[i])
		}
		tm += h
		if s[1] <= 0 {
			f := prev[1] / (prev[1] - s[1])
			s[0] = prev[0] + f*(s[0]-prev[0])
			tm -= (1 - f) * h
		}
	}
	if math.Abs(got.Distance-s[0]) > 2e-3 || math.Abs(got.Time-tm) > 2e-3 {
		t.Errorf("DP: %.5f m %.5f s, RK4: %.5f m %.5f s", got.Distance, got.Time, s[0], tm)
	}
	if len(got.Path) > 2000 {
		t.Errorf("adaptive stepping took %d steps", len(got.Path))
	}
}

func axpy(s, k State, h float64) State {
	for i := range s {
		s[i] += h * k[i]
	}
	return s
}

func TestGlideFromTrimFollowsTheGlideSlope(t *testing.T) {
	_, m := load(t, "glider")
	tr, _ := m.FindTrim()
	f := m.Simulate(tr.TrimState(3), DefaultSim)
	if want := 3 * tr.LD; math.Abs(f.Distance-want)/want > 0.01 {
		t.Errorf("from trim at 3 m: %.3f m, glide slope says %.3f m", f.Distance, want)
	}
	if f.Stalls != 0 || f.Loop {
		t.Error("steady glide stalled or looped")
	}
}

func TestHeadwindShortensTheFlight(t *testing.T) {
	d, m := load(t, "dart")
	l := d.Launch
	s0 := LaunchState(l.Speed, l.Angle, l.AoA, l.Height, l.PitchRate)
	calm := m.Simulate(s0, DefaultSim)
	opt := DefaultSim
	opt.Wind = 1
	windy := m.Simulate(s0, opt)
	if want := calm.Distance - calm.Time; math.Abs(windy.Distance-want) > 1e-3 {
		t.Errorf("steady headwind should subtract wind×time: %.4f vs %.4f", windy.Distance, want)
	}
}

func TestHostileLaunchesStayFinite(t *testing.T) {
	_, m := load(t, "dart")
	for _, s0 := range []State{
		LaunchState(30, 80, 30, 20, 1000),
		LaunchState(0.5, -60, -20, 0.01, -1000),
		LaunchState(25, 0, 30, 1, 0),
		{0, 1, 0, 0, 0, 0},
		{0, 1, 1e-9, math.Pi, 0, 0},
	} {
		f := m.Simulate(s0, SimOptions{MaxTime: 30, MaxSteps: 50000})
		if math.IsNaN(f.Distance) || math.IsInf(f.Distance, 0) || math.IsNaN(f.Time) {
			t.Errorf("launch %v gave %+v", s0, f)
		}
		if f.Time > 30+1e-9 {
			t.Errorf("ran past the time limit: %g", f.Time)
		}
	}
}

func TestStepBudgetIsEnforced(t *testing.T) {
	_, m := load(t, "dart")
	f := m.Simulate(LaunchState(7, 5, 2, 1.7, 0), SimOptions{MaxTime: 60, MaxSteps: 3})
	if !f.Diverged {
		t.Error("step budget exceeded without being reported")
	}
}

func TestPolhamusVortexLift(t *testing.T) {
	_, m := load(t, "dart")
	// At small angles the potential term dominates: CL ≈ CLα·α.
	a := 0.02
	c := m.Aero(a, 0, 5)
	lin := m.CL0 + m.CLd*m.Elevator + m.Kp*a
	if math.Abs(c.CL-lin) > 0.01 {
		t.Errorf("small-angle CL %g vs linear %g", c.CL, lin)
	}
	// At 15° the vortex term adds a lot on a slender wing.
	m2 := *m
	m2.Kv = 0
	if m.Aero(0.26, 0, 5).CL < 1.3*m2.Aero(0.26, 0, 5).CL {
		t.Error("vortex lift missing")
	}
}

func TestModesAgreeWithSimulationAndLanchesterLimit(t *testing.T) {
	_, m := load(t, "dart")
	tr, _ := m.FindTrim()
	modes, _ := m.Modes(tr)
	var ph Mode
	for _, md := range modes {
		if md.Name == "phugoid" {
			ph = md
		}
	}
	if ph.Period == 0 || ph.Zeta <= 0 {
		t.Fatalf("dart should have a damped phugoid: %+v", modes)
	}
	// Paper planes break Lanchester's assumption (pitch-damping lag), so
	// the true phugoid must be slower than his estimate.
	w, _ := Lanchester(tr)
	if imag(ph.Lambda) >= w {
		t.Errorf("phugoid %.3f rad/s should be slower than Lanchester %.3f", imag(ph.Lambda), w)
	}
}
