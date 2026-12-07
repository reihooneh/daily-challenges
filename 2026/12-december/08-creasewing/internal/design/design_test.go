package design

import (
	"bytes"
	"math"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

const minimal = "name = Test\nsurface wing\n root_chord = 100\n semispan = 100\nend\n"

func TestParseExamples(t *testing.T) {
	files, _ := filepath.Glob("../../examples/*.plane")
	if len(files) < 3 {
		t.Fatal("examples missing")
	}
	for _, f := range files {
		d, err := LoadFile(f)
		if err != nil {
			t.Fatalf("%s: %v", f, err)
		}
		if mp := d.Mass(); mp.Mass < 0.003 || mp.Mass > 0.008 {
			t.Errorf("%s: mass %.2f g is not an A4 sheet", f, mp.Mass*1e3)
		}
		if len(d.Warnings) > 0 {
			t.Errorf("%s: warnings %v", f, d.Warnings)
		}
	}
}

func TestDefaults(t *testing.T) {
	d, err := Parse(strings.NewReader(minimal))
	if err != nil {
		t.Fatal(err)
	}
	s := d.Surfaces[0]
	if s.TipChord != 100 || s.TipLE != 0 || d.GSM != 80 || d.Launch.Speed != 6 {
		t.Errorf("defaults not applied: %+v %+v", s, d.Launch)
	}
}

func TestMassOfARectangleIsExact(t *testing.T) {
	d, _ := Parse(strings.NewReader(minimal + "ballast b\n mass = 1\n x = 0\nend\n"))
	mp := d.Mass()
	paper := 2 * 0.1 * 0.1 * 80e-3 // kg
	if math.Abs(mp.Mass-(paper+0.001)) > 1e-12 {
		t.Errorf("mass %g", mp.Mass)
	}
	wantX := (paper * 0.05) / (paper + 0.001)
	if math.Abs(mp.XCG-wantX) > 1e-9 {
		t.Errorf("CG %g, want %g", mp.XCG, wantX)
	}
	// Inertia: plate (m c²/12 + m d²) plus point mass.
	want := paper*0.01/12 + paper*math.Pow(0.05-wantX, 2) + 0.001*wantX*wantX
	if math.Abs(mp.Iyy-want)/want > 1e-9 {
		t.Errorf("Iyy %g, want %g", mp.Iyy, want)
	}
}

func TestCentroidOfSweptTrapezoid(t *testing.T) {
	s := Surface{RootLE: 0, RootChord: 200, TipLE: 150, TipChord: 50, Semispan: 72}
	// Brute force: sample the planform on a fine grid.
	num, den := 0.0, 0.0
	for i := 0; i < 2000; i++ {
		e := (float64(i) + 0.5) / 2000
		le, c := 150*e, 200-150*e
		for j := 0; j < 200; j++ {
			x := le + c*(float64(j)+0.5)/200
			num += x * c
			den += c
		}
	}
	if math.Abs(s.CentroidX()-num/den) > 0.05 {
		t.Errorf("centroid %g vs brute force %g", s.CentroidX(), num/den)
	}
}

func TestHostileInputIsRejected(t *testing.T) {
	cases := map[string]string{
		"no surface":        "name = x\n",
		"unknown key":       minimal + "colour = 3\n",
		"unknown block":     "wing\n",
		"NaN":               "gsm = NaN\n" + minimal,
		"Inf":               "gsm = +Inf\n" + minimal,
		"hex float":         "gsm = 0x1p4\n" + minimal,
		"out of range":      "gsm = 1e9\n" + minimal,
		"negative chord":    "surface w\n root_chord = -5\n semispan = 10\nend\n",
		"missing end":       "surface w\n root_chord = 100\n semispan = 10\n",
		"stray end":         "end\n" + minimal,
		"no equals":         minimal + "gsm 80\n",
		"control chars":     "name = a\x01b\n" + minimal,
		"too many surfaces": strings.Repeat("surface w\n root_chord = 10\n semispan = 10\nend\n", 5),
		"too many ballast":  minimal + strings.Repeat("ballast b\n mass = 1\n x = 1\nend\n", 9),
		"ballast without x": minimal + "ballast b\n mass = 1\nend\n",
		"long line":         minimal + "name = " + strings.Repeat("a", 400) + "\n",
		"too many lines":    minimal + strings.Repeat("\n", MaxLines+5),
		"launch twice":      minimal + "launch\nend\nlaunch\nend\n",
		"bad sheet":         "sheet = 10x99999\n" + minimal,
		"huge tip":          "surface w\n root_chord = 10\n tip_chord = 900\n semispan = 10\nend\n",
	}
	for name, src := range cases {
		if _, err := Parse(strings.NewReader(src)); err == nil {
			t.Errorf("%s: accepted", name)
		}
	}
}

func TestErrorsNameTheLine(t *testing.T) {
	_, err := Parse(strings.NewReader("name = a\n\nsurface w\n chord = 3\nend\n"))
	if err == nil || !strings.Contains(err.Error(), "line 4") {
		t.Errorf("error %v should name line 4", err)
	}
}

func TestLongNameIsTruncated(t *testing.T) {
	d, err := Parse(strings.NewReader("name = " + strings.Repeat("é", 100) + "\n" + minimal[len("name = Test\n"):]))
	if err != nil {
		t.Fatal(err)
	}
	if n := len([]rune(d.Name)); n != maxNameRunes {
		t.Errorf("name has %d runes", n)
	}
}

func TestLoadFileRefusesNonRegularAndHugeFiles(t *testing.T) {
	dir := t.TempDir()
	if _, err := LoadFile(dir); err == nil {
		t.Error("directory accepted")
	}
	big := filepath.Join(dir, "big.plane")
	os.WriteFile(big, bytes.Repeat([]byte("#"), MaxFileBytes+10), 0o600)
	if _, err := LoadFile(big); err == nil {
		t.Error("oversized file accepted")
	}
	good := filepath.Join(dir, "ok.plane")
	os.WriteFile(good, []byte(minimal), 0o600)
	link := filepath.Join(dir, "link.plane")
	if os.Symlink(good, link) == nil {
		if _, err := LoadFile(link); err == nil {
			t.Error("symlink followed")
		}
	}
	if _, err := LoadFile(filepath.Join(dir, "missing")); err == nil {
		t.Error("missing file accepted")
	}
}

func TestWriteRoundTrip(t *testing.T) {
	d, err := LoadFile("../../examples/tailed.plane")
	if err != nil {
		t.Fatal(err)
	}
	d.Name = "evil # name = injected\nsurface"
	var buf bytes.Buffer
	if err := Write(&buf, d); err != nil {
		t.Fatal(err)
	}
	back, err := Parse(&buf)
	if err != nil {
		t.Fatalf("re-parse: %v\n%s", err, buf.String())
	}
	if len(back.Surfaces) != len(d.Surfaces) || len(back.Masses) != len(d.Masses) {
		t.Fatal("structure lost")
	}
	a, b := d.Mass(), back.Mass()
	if math.Abs(a.Mass-b.Mass) > 1e-9 || math.Abs(a.XCG-b.XCG) > 1e-6 {
		t.Errorf("mass changed: %+v vs %+v", a, b)
	}
	if math.Abs(back.SheetMM2-d.SheetMM2) > 1 {
		t.Errorf("sheet %g vs %g", back.SheetMM2, d.SheetMM2)
	}
}

func TestCloneIsDeep(t *testing.T) {
	d, _ := Parse(strings.NewReader(minimal))
	c := d.Clone()
	c.Surfaces[0].RootChord = 1
	if d.Surfaces[0].RootChord == 1 {
		t.Error("clone shares surfaces")
	}
}

func FuzzParse(f *testing.F) {
	f.Add(minimal)
	f.Add("surface w\nroot_chord=1e308\nend")
	f.Fuzz(func(t *testing.T, s string) {
		d, err := Parse(strings.NewReader(s))
		if err == nil {
			mp := d.Mass()
			if math.IsNaN(mp.Mass) {
				t.Fatal("NaN mass from accepted design")
			}
		}
	})
}
