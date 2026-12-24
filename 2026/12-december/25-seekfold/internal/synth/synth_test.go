package synth

import (
	"math/rand/v2"
	"testing"

	"github.com/reihooneh/daily-challenges/seekfold/internal/terrain"
)

func TestGeneratedScenariosAreValid(t *testing.T) {
	rng := rand.New(rand.NewPCG(1, 1))
	for k := 0; k < 30; k++ {
		o := Defaults()
		o.Side = 16 + rng.IntN(40)
		s := Scenario(rng, o)
		if err := s.Validate(); err != nil {
			t.Fatal(err)
		}
	}
}

func TestWalkerStaysOnPassableGround(t *testing.T) {
	rng := rand.New(rand.NewPCG(2, 2))
	for k := 0; k < 40; k++ {
		s := Scenario(rng, Defaults())
		g := terrain.FromScenario(s)
		w := Simulate(rng, s, g, 6)
		if len(w.Track) != 6*4+1 {
			t.Fatalf("track has %d points", len(w.Track))
		}
		off := false
		for _, c := range w.Track {
			if c < 0 {
				off = true
				continue
			}
			if off {
				t.Fatal("came back after leaving the map")
			}
			if !g.Pass[c] {
				t.Fatalf("walker (%s) stood on impassable cell %d", w.Strategy, c)
			}
		}
	}
}

func TestStudySmall(t *testing.T) {
	o := Defaults()
	o.Side, o.Periods = 20, 2
	r := Study(4, 3, o)
	if r.N != 4 || r.InMap+r.LeftMap != 4 {
		t.Fatalf("%+v", r)
	}
	for k := range Planners {
		if r.PredPOS[k] < 0 || r.PredPOS[k] > 1 {
			t.Fatal("POS outside [0,1]")
		}
	}
	if r.PredPOS[0] < r.PredPOS[3]-1e-12 {
		t.Fatal("FAB predicted worse than uniform")
	}
}
