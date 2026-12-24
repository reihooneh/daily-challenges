package motion

import (
	"math"
	"math/rand/v2"
	"strings"
	"testing"

	"github.com/reihooneh/daily-challenges/seekfold/internal/scenario"
	"github.com/reihooneh/daily-challenges/seekfold/internal/terrain"
)

// flat builds a flat open square map with the last-seen point in the middle.
func flat(side int, strategies map[string]float64, speed, stopScale float64) (*scenario.Scenario, *terrain.Grid, *Model) {
	s := &scenario.Scenario{CellSize: 50, HoursSinceLastSeen: 1,
		IPP:     scenario.IPP{X: side / 2, Y: side / 2},
		Profile: scenario.Profile{Strategies: strategies, SpeedKmh: speed, StopShape: 1.5, StopScaleHours: stopScale},
		Plan: scenario.Plan{Periods: 1, PeriodHours: 1, Effort: []float64{1}, SearcherSpeedKmh: 1,
			SweepWidth: map[string]float64{"open": 50, "forest": 20, "scrub": 10, "track": 60}}}
	for y := 0; y < side; y++ {
		s.Elevation = append(s.Elevation, make([]float64, side))
		s.Landcover = append(s.Landcover, strings.Repeat(".", side))
		seg := strings.Repeat("A", side/2) + strings.Repeat("B", side-side/2)
		s.Segments = append(s.Segments, seg)
	}
	if err := s.Validate(); err != nil {
		panic(err)
	}
	g := terrain.FromScenario(s)
	return s, g, New(s, g)
}

func TestMassIsConserved(t *testing.T) {
	_, _, m := flat(15, map[string]float64{"random": 1, "outward": 1, "stay": 1}, 3, 2)
	st := m.NewState(1.5)
	before := st.Total()
	m.Advance(st, 3)
	if d := math.Abs(st.Total() - before); d > 1e-12 {
		t.Fatalf("mass changed by %g", d)
	}
	for k := range st.Mov {
		for i := range st.Mov[k] {
			if st.Mov[k][i] < 0 || st.Stop[k][i] < 0 {
				t.Fatal("negative probability")
			}
		}
	}
}

// On flat open ground a random walker's mean squared displacement grows as
// t * sum_d rate_d * dist_d^2 exactly (the time-discretised chain keeps the
// second moment of the continuous one while no mass reaches the edge).
func TestRandomWalkSecondMoment(t *testing.T) {
	side := 61
	_, g, m := flat(side, map[string]float64{"random": 1}, 0.5, 200)
	h := m.Hyps[0]
	i0 := m.IPP
	sumRD2 := 0.0
	for d := 0; d < 8; d++ {
		sumRD2 += h.rate[i0*8+d] * math.Pow(g.StepDist(d), 2)
	}
	st := m.NewState(0)
	hours := 1.0
	m.Advance(st, hours)
	msd, tot := 0.0, 0.0
	for i := range st.Mov[0] {
		p := st.Mov[0][i] + st.Stop[0][i]
		dx := float64(i%side-side/2) * g.Cell
		dy := float64(i/side-side/2) * g.Cell
		msd += p * (dx*dx + dy*dy)
		tot += p
	}
	if st.Row[0] > 1e-9 {
		t.Fatalf("mass reached the edge: %g", st.Row[0])
	}
	// Only people still walking move: sum the survival at each substep.
	dt := scenario.Tick / float64(h.nsub)
	want := 0.0
	for k := 0; k < int(math.Round(hours/dt)); k++ {
		want += math.Exp(-h.cumHazard(float64(k)*dt)) * dt * sumRD2
	}
	if math.Abs(msd/tot-want)/want > 1e-9 {
		t.Fatalf("MSD %g, want %g", msd/tot, want)
	}
}

// The share of people who have stopped is the Weibull CDF, whatever the
// terrain, because stopping does not depend on position.
func TestStoppingIsWeibull(t *testing.T) {
	_, _, m := flat(41, map[string]float64{"random": 1}, 0.5, 3)
	st := m.NewState(0)
	for _, hrs := range []float64{0.5, 1, 2.5} {
		m.Advance(st, hrs-st.T)
		stopped := 0.0
		for _, v := range st.Stop[0] {
			stopped += v
		}
		want := 1 - math.Exp(-math.Pow(hrs/3, 1.5))
		// People who walked off the map stop off the map: allow for them.
		if math.Abs(stopped-want) > st.Row[0]+1e-12 || st.Row[0] > 1e-6 {
			t.Fatalf("t=%v stopped %v want %v", hrs, stopped, want)
		}
	}
}

// Backward is the adjoint of Advance: <F a, b> + row(F a) = <a, B b>.
func TestBackwardIsAdjoint(t *testing.T) {
	_, _, m := flat(9, map[string]float64{"random": 1, "uphill": 1, "outward": 1}, 2.5, 1.5)
	rng := rand.New(rand.NewPCG(4, 5))
	n := 81
	st := &State{T: 0.5, Row: make([]float64, len(m.Hyps))}
	for range m.Hyps {
		a, b := make([]float64, n), make([]float64, n)
		for i := range a {
			a[i], b[i] = rng.Float64(), rng.Float64()
		}
		st.Mov = append(st.Mov, a)
		st.Stop = append(st.Stop, b)
	}
	bm, bs := make([]float64, n), make([]float64, n)
	for i := range bm {
		bm[i], bs[i] = rng.Float64(), rng.Float64()
	}
	lhsBefore := make([]float64, len(m.Hyps))
	for k := range m.Hyps {
		vm, vs := m.Backward(k, bm, bs, st.T, 1.25)
		for i := 0; i < n; i++ {
			lhsBefore[k] += st.Mov[k][i]*vm[i] + st.Stop[k][i]*vs[i]
		}
	}
	m.Advance(st, 1.25)
	for k := range m.Hyps {
		rhs := st.Row[k]
		for i := 0; i < n; i++ {
			rhs += st.Mov[k][i]*bm[i] + st.Stop[k][i]*bs[i]
		}
		if math.Abs(rhs-lhsBefore[k]) > 1e-9*math.Abs(rhs) {
			t.Fatalf("hyp %d: %v vs %v", k, lhsBefore[k], rhs)
		}
	}
}

// Bayes by hand: two hypotheses, a stationary-ish person and a walker,
// an unsuccessful search near the start. The posterior must equal
// prior * P(missed | hypothesis) / evidence computed independently.
func TestNegativeSearchUpdatesHypotheses(t *testing.T) {
	s, g, m := flat(11, map[string]float64{"random": 1, "stay": 1}, 3, 100)
	rates := g.SegmentRates(s.Plan.SweepWidth, s.Plan.SearcherSpeedKmh)
	s.Searches = []scenario.Search{{Segment: "B", Hour: 0.5, POD: 0.8}}
	st, log := m.Replay(s, rates)
	// Independent computation: propagate each hypothesis to 0.5 h and
	// measure its mass in segment B.
	ref := m.NewState(0)
	m.Advance(ref, 0.5)
	post := make([]float64, 2)
	ev := 0.0
	for k := range post {
		inB := 0.0
		for _, i := range g.SegCells[1] {
			inB += ref.Mov[k][i] + ref.Stop[k][i]
		}
		post[k] = m.Hyps[k].Prior * (1 - 0.8*inB/m.Hyps[k].Prior)
		ev += post[k]
	}
	got := st.Posterior()
	for k := range post {
		if math.Abs(got[k]-post[k]/ev) > 1e-12 {
			t.Fatalf("posterior %v, want %v", got, []float64{post[0] / ev, post[1] / ev})
		}
	}
	if math.Abs(log[0].Evidence-ev) > 1e-12 {
		t.Fatalf("evidence %v want %v", log[0].Evidence, ev)
	}
}

func TestNeutralClueChangesNothing(t *testing.T) {
	_, _, m := flat(9, map[string]float64{"random": 1}, 2, 5)
	a := m.NewState(1)
	m.Advance(a, 1)
	b := a.Clone()
	m.Clue(b, scenario.Clue{X: 2, Y: 2, Sigma: 2, LR: 1})
	for i := range a.Mov[0] {
		if a.Mov[0][i] != b.Mov[0][i] {
			t.Fatal("LR=1 clue changed the map")
		}
	}
}

func TestWaterBlocksAndRouteFollowsTrack(t *testing.T) {
	s, _, _ := flat(15, map[string]float64{"route": 1}, 2, 100)
	// A track along row 7 and a wall of water at column 3.
	for y := range s.Landcover {
		row := []byte(s.Landcover[y])
		row[3] = scenario.Water
		if y == 7 {
			for x := 4; x < 15; x++ {
				row[x] = scenario.Track
			}
		}
		s.Landcover[y] = string(row)
	}
	if err := s.Validate(); err != nil {
		t.Fatal(err)
	}
	g := terrain.FromScenario(s)
	m := New(s, g)
	st := m.NewState(0)
	m.Advance(st, 2)
	p, _ := st.Map()
	onTrack, west := 0.0, 0.0
	for i, v := range p {
		if i/g.W == 7 {
			onTrack += v
		}
		if i%g.W < 3 {
			west += v
		}
	}
	if west != 0 {
		t.Fatalf("probability crossed the water: %g", west)
	}
	if onTrack < 0.3 {
		t.Fatalf("a route follower should stay near the track, got %.2f on it", onTrack)
	}
}
