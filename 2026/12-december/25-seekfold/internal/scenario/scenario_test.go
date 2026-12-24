package scenario

import (
	"encoding/json"
	"math/rand/v2"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func validJSON() string {
	return `{
 "name": "test",
 "cellSize": 50,
 "elevation": [[0,0,0,0],[0,1,2,0],[0,0,0,0]],
 "landcover": ["..ff", ".tt.", "ws.#"],
 "segments":  ["AABB", "AABB", "-ABB"],
 "ipp": {"x": 1, "y": 1, "sigma": 0},
 "hoursSinceLastSeen": 2,
 "profile": {"strategies": {"random": 1, "stay": 1}, "speedKmh": 2, "stopShape": 1.5, "stopScaleHours": 5},
 "searches": [{"segment": "A", "hour": 1, "effort": 4}, {"segment": "B", "hour": 1.5, "pod": 0.4}],
 "clues": [{"x": 3, "y": 0, "hour": 1.25, "sigma": 1, "lr": 4, "note": "glove"}],
 "plan": {"periods": 2, "periodHours": 1, "effort": [4, 6], "searcherSpeedKmh": 1.5,
          "sweepWidth": {"open": 50, "forest": 20, "scrub": 10, "track": 60}, "segmentCap": 0}
}`
}

func TestValidScenario(t *testing.T) {
	s, err := Parse([]byte(validJSON()))
	if err != nil {
		t.Fatal(err)
	}
	if s.W != 4 || s.H != 3 || len(s.SegNames) != 2 || s.SegNames[0] != "A" {
		t.Fatalf("derived values wrong: %d %d %v", s.W, s.H, s.SegNames)
	}
	if s.Hypotheses() != 2 || len(s.Profile.SpeedFactors) != 1 {
		t.Fatalf("hypotheses %d", s.Hypotheses())
	}
}

// mutate decodes the valid scenario into a generic map, applies f and
// re-encodes it.
func mutate(t *testing.T, f func(m map[string]any)) []byte {
	t.Helper()
	var m map[string]any
	if err := json.Unmarshal([]byte(validJSON()), &m); err != nil {
		t.Fatal(err)
	}
	f(m)
	b, err := json.Marshal(m)
	if err != nil {
		t.Fatal(err)
	}
	return b
}

func TestRejectsBadInput(t *testing.T) {
	sub := func(m map[string]any, k string) map[string]any { return m[k].(map[string]any) }
	cases := map[string]func(m map[string]any){
		"unknown field":    func(m map[string]any) { m["extra"] = 1 },
		"cell size":        func(m map[string]any) { m["cellSize"] = 0 },
		"ragged elevation": func(m map[string]any) { m["elevation"] = [][]float64{{0, 0, 0, 0}, {0, 0}, {0, 0, 0, 0}} },
		"huge elevation":   func(m map[string]any) { m["elevation"].([]any)[0].([]any)[0] = 1e6 },
		"bad cover":        func(m map[string]any) { m["landcover"].([]any)[0] = "..x." },
		"short cover row":  func(m map[string]any) { m["landcover"].([]any)[0] = "..." },
		"bad segment char": func(m map[string]any) { m["segments"].([]any)[0] = "AA<B" },
		"ipp on water":     func(m map[string]any) { sub(m, "ipp")["x"], sub(m, "ipp")["y"] = 0, 2 },
		"ipp off map":      func(m map[string]any) { sub(m, "ipp")["x"] = 9 },
		"hours off tick":   func(m map[string]any) { m["hoursSinceLastSeen"] = 2.1 },
		"hours too long":   func(m map[string]any) { m["hoursSinceLastSeen"] = 100 },
		"unknown strategy": func(m map[string]any) { sub(m, "profile")["strategies"] = map[string]any{"teleport": 1} },
		"zero strategies":  func(m map[string]any) { sub(m, "profile")["strategies"] = map[string]any{"random": 0} },
		"negative weight":  func(m map[string]any) { sub(m, "profile")["strategies"] = map[string]any{"random": -1, "stay": 2} },
		"speed":            func(m map[string]any) { sub(m, "profile")["speedKmh"] = 50 },
		"speed weights": func(m map[string]any) {
			sub(m, "profile")["speedFactors"] = []float64{1, 2}
			sub(m, "profile")["speedWeights"] = []float64{1}
		},
		"unknown search seg":  func(m map[string]any) { m["searches"].([]any)[0].(map[string]any)["segment"] = "Z" },
		"search in future":    func(m map[string]any) { m["searches"].([]any)[0].(map[string]any)["hour"] = 3 },
		"effort and pod":      func(m map[string]any) { m["searches"].([]any)[0].(map[string]any)["pod"] = 0.5 },
		"pod of one":          func(m map[string]any) { m["searches"].([]any)[1].(map[string]any)["pod"] = 1 },
		"clue off map":        func(m map[string]any) { m["clues"].([]any)[0].(map[string]any)["x"] = -1 },
		"clue sigma":          func(m map[string]any) { m["clues"].([]any)[0].(map[string]any)["sigma"] = 0 },
		"long note":           func(m map[string]any) { m["clues"].([]any)[0].(map[string]any)["note"] = strings.Repeat("x", 201) },
		"zero periods":        func(m map[string]any) { sub(m, "plan")["periods"] = 0 },
		"too many periods":    func(m map[string]any) { sub(m, "plan")["periods"] = 17 },
		"effort length":       func(m map[string]any) { sub(m, "plan")["effort"] = []float64{1} },
		"missing sweep width": func(m map[string]any) { delete(sub(m, "plan")["sweepWidth"].(map[string]any), "forest") },
		"extra sweep width":   func(m map[string]any) { sub(m, "plan")["sweepWidth"].(map[string]any)["lava"] = 3 },
		"horizon": func(m map[string]any) {
			m["hoursSinceLastSeen"] = 72
			sub(m, "plan")["periods"] = 16
			sub(m, "plan")["periodHours"] = 12
			sub(m, "plan")["effort"] = make([]float64, 16)
		},
		"too many rows": func(m map[string]any) {
			rows := make([][]float64, MaxSide+1)
			lc := make([]string, MaxSide+1)
			for i := range rows {
				rows[i] = []float64{0, 0, 0, 0}
				lc[i] = "...."
			}
			m["elevation"], m["landcover"], m["segments"] = rows, lc, lc
		},
	}
	for name, f := range cases {
		t.Run(name, func(t *testing.T) {
			if _, err := Parse(mutate(t, f)); err == nil {
				t.Fatalf("accepted %s", name)
			}
		})
	}
}

func TestRejectsTrailingAndMalformed(t *testing.T) {
	for _, in := range []string{validJSON() + "{}", validJSON() + "x", "", "null", "[]", `{"cellSize": 1e999}`, strings.Repeat("[", 10000)} {
		if _, err := Parse([]byte(in)); err == nil {
			t.Fatalf("accepted %.40q", in)
		}
	}
}

func TestLoadRefusesNonRegularAndLarge(t *testing.T) {
	dir := t.TempDir()
	good := filepath.Join(dir, "s.json")
	if err := os.WriteFile(good, []byte(validJSON()), 0o600); err != nil {
		t.Fatal(err)
	}
	if _, err := Load(good); err != nil {
		t.Fatal(err)
	}
	link := filepath.Join(dir, "link.json")
	if err := os.Symlink(good, link); err == nil {
		if _, err := Load(link); err == nil {
			t.Fatal("followed a symlink")
		}
	}
	if _, err := Load(dir); err == nil {
		t.Fatal("read a directory")
	}
	big := filepath.Join(dir, "big.json")
	if err := os.WriteFile(big, make([]byte, MaxFileBytes+1), 0o600); err != nil {
		t.Fatal(err)
	}
	if _, err := Load(big); err == nil {
		t.Fatal("read an oversized file")
	}
}

// Property: random byte mutations of a valid file never panic, and anything
// accepted still satisfies the size invariants.
func TestMutationsNeverPanic(t *testing.T) {
	rng := rand.New(rand.NewPCG(1, 2))
	base := []byte(validJSON())
	for k := 0; k < 3000; k++ {
		b := append([]byte(nil), base...)
		for j := 0; j < 1+rng.IntN(4); j++ {
			b[rng.IntN(len(b))] = byte(rng.IntN(256))
		}
		s, err := Parse(b)
		if err == nil && (s.W < MinSide || s.W > MaxSide || s.H < MinSide || s.H > MaxSide || len(s.SegNames) == 0) {
			t.Fatalf("accepted an inconsistent scenario: %q", b)
		}
	}
}

func FuzzParse(f *testing.F) {
	f.Add([]byte(validJSON()))
	f.Add([]byte(`{}`))
	f.Fuzz(func(t *testing.T, b []byte) {
		s, err := Parse(b)
		if err != nil {
			return
		}
		if s.W*s.H > MaxSide*MaxSide || s.Plan.Periods > MaxPeriods || s.Hypotheses() > MaxHypotheses {
			t.Fatal("limits not enforced")
		}
	})
}
