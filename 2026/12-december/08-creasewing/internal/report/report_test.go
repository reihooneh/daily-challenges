package report

import (
	"bytes"
	"strings"
	"testing"

	"github.com/reihooneh/daily-challenges/creasewing/internal/design"
	"github.com/reihooneh/daily-challenges/creasewing/internal/flight"
	"github.com/reihooneh/daily-challenges/creasewing/internal/montecarlo"
	"github.com/reihooneh/daily-challenges/creasewing/internal/vlm"
)

func TestHTMLEscapesHostileNames(t *testing.T) {
	d, err := design.LoadFile("../../examples/dart.plane")
	if err != nil {
		t.Fatal(err)
	}
	d.Name = `<script>alert(1)</script>"><img src=x onerror=alert(2)>`
	m, _ := flight.Build(d, vlm.DefaultOptions)
	tr, _ := m.FindTrim()
	modes, _ := m.Modes(tr)
	dr, _ := montecarlo.LatinHypercube(30, 1, false)
	l := d.Launch
	nom := montecarlo.Nominal{Speed: l.Speed, Angle: l.Angle, AoA: l.AoA, Height: l.Height}
	in := Input{Model: m, Trim: &tr, Modes: modes, Batch: montecarlo.Run(m, nom, montecarlo.HumanThrow, dr, 10, 1),
		Nominal: m.Simulate(flight.LaunchState(l.Speed, l.Angle, l.AoA, l.Height, 0), flight.DefaultSim),
		Notes:   []string{"<b>note</b>"}}
	var buf bytes.Buffer
	if err := WriteHTML(&buf, in); err != nil {
		t.Fatal(err)
	}
	out := buf.String()
	if strings.Contains(out, "<script>") || strings.Contains(out, "<img") || strings.Contains(out, "<b>note") {
		t.Error("user text reached the page unescaped")
	}
	if !strings.Contains(out, "Content-Security-Policy") || strings.Contains(out, "http://") {
		t.Error("page must carry a CSP and make no external requests")
	}
	if strings.Count(out, "<svg") != 6 {
		t.Errorf("expected 6 charts, got %d", strings.Count(out, "<svg"))
	}
	if strings.Contains(out, "NaN") {
		t.Error("NaN in the report")
	}
}

func TestSideViewAndHistogramBounds(t *testing.T) {
	f := flight.Flight{Path: []flight.Sample{{X: 0, H: 1}, {X: 3, H: 2}, {X: 6, H: 0}}}
	if SideView([]flight.Flight{f}, 5, 5) != "" || SideView(nil, 40, 10) != "" {
		t.Error("bad sizes should give empty output")
	}
	sv := SideView([]flight.Flight{f}, 40, 10)
	if !strings.Contains(sv, "*") || strings.Count(sv, "\n") != 12 {
		t.Errorf("side view:\n%s", sv)
	}
	if Histogram(nil, 5, 20, "m") != "" {
		t.Error("empty histogram")
	}
	h := Histogram([]float64{1, 1, 1}, 4, 20, "m") // zero range must not divide by zero
	if !strings.Contains(h, "3") {
		t.Errorf("histogram:\n%s", h)
	}
}

func TestTableAligns(t *testing.T) {
	out := Table([]string{"a", "bb"}, [][]string{{"long name", "1"}, {"x", "22"}})
	lines := strings.Split(strings.TrimSpace(out), "\n")
	if len(lines) != 4 || len([]rune(lines[2])) != len([]rune(lines[3])) {
		t.Errorf("table:\n%s", out)
	}
}

func TestTicks(t *testing.T) {
	tk := ticks(0, 7.3, 6)
	if tk[0] != 0 || tk[len(tk)-1] > 7.3 || len(tk) < 4 {
		t.Errorf("ticks %v", tk)
	}
	if len(ticks(1, 1, 4)) != 1 {
		t.Error("degenerate range")
	}
}
