package report

import (
	"bytes"
	"crypto/sha256"
	"encoding/base64"
	"math/rand/v2"
	"strings"
	"testing"

	"github.com/reihooneh/daily-challenges/seekfold/internal/motion"
	"github.com/reihooneh/daily-challenges/seekfold/internal/scenario"
	"github.com/reihooneh/daily-challenges/seekfold/internal/search"
	"github.com/reihooneh/daily-challenges/seekfold/internal/synth"
	"github.com/reihooneh/daily-challenges/seekfold/internal/terrain"
)

func page(t *testing.T) *Page {
	o := synth.Defaults()
	o.Side, o.Periods = 16, 2
	s := synth.Scenario(rand.New(rand.NewPCG(5, 5)), o)
	s.Name = `<script>alert(1)</script> & "co"`
	s.Clues = []scenario.Clue{{X: 3, Y: 3, Hour: 1, Sigma: 1, LR: 3, Note: `<img src=x onerror=alert(1)>`}}
	if err := s.Validate(); err != nil {
		t.Fatal(err)
	}
	g := terrain.FromScenario(s)
	m := motion.New(s, g)
	rates := g.SegmentRates(s.Plan.SweepWidth, s.Plan.SearcherSpeedKmh)
	st, log := m.Replay(s, rates)
	st.Normalize()
	spec := search.Spec{Periods: 2, PeriodHours: 2, Budget: s.Plan.Effort, Rate: rates}
	r, err := search.FAB(m, st, spec)
	if err != nil {
		t.Fatal(err)
	}
	mp, row := st.Map()
	return &Page{S: s, G: g, M: m, Map: mp, Row: row, Post: st.Posterior(), Events: log, Spec: spec, Plan: r,
		Baseline: []*search.Result{search.Uniform(m, st, spec)}, BaseName: []string{"Uniform"}, PosQ: []float64{0.1, 0.2, 0.3}}
}

func TestHTMLIsSafe(t *testing.T) {
	var b bytes.Buffer
	if err := WriteHTML(&b, page(t)); err != nil {
		t.Fatal(err)
	}
	h := b.String()
	for _, bad := range []string{"<script", "<img", "style=\"", "http://", "https://", "@import", "url(http"} {
		if strings.Contains(h, bad) {
			t.Fatalf("report contains %q", bad)
		}
	}
	sum := sha256.Sum256([]byte(style))
	if !strings.Contains(h, base64.StdEncoding.EncodeToString(sum[:])) || !strings.Contains(h, "<style>"+style+"</style>") {
		t.Fatal("CSP hash does not match the style block")
	}
	if !strings.Contains(h, "&lt;script&gt;") {
		t.Fatal("name not escaped")
	}
}

func TestTextMap(t *testing.T) {
	p := page(t)
	var b bytes.Buffer
	TextMap(&b, p.G, p.Map, p.M.IPP, p.S.Clues)
	lines := strings.Split(strings.TrimRight(b.String(), "\n"), "\n")
	if len(lines) != p.G.H+2 {
		t.Fatalf("%d lines", len(lines))
	}
	if !strings.Contains(b.String(), "X") || !strings.Contains(b.String(), "!") {
		t.Fatal("last-seen point or clue missing")
	}
}

func TestBandsNest(t *testing.T) {
	p := page(t)
	b := BandOf(p.Map)
	for i, k := range b {
		if k >= 0 {
			for j, kk := range b {
				if kk >= 0 && kk < k && p.Map[j] < p.Map[i]-1e-15 {
					t.Fatal("an inner band holds a less likely cell than an outer one")
				}
			}
		}
	}
}
