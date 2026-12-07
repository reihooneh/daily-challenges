package design

import (
	"fmt"
	"io"
	"math"
	"strings"
)

// Write serialises a design in the same format Parse reads, so a tuned
// design can be saved and read back.
func Write(w io.Writer, d *Design) error {
	safe := func(s string) string {
		// Names never carry comment marks, separators or spaces that would change the parse.
		s = strings.Map(func(r rune) rune {
			if r == '#' || r == '=' || r < 0x20 || r == 0x7f {
				return -1
			}
			return r
		}, s)
		return strings.TrimSpace(s)
	}
	label := func(s string) string { return strings.ReplaceAll(safe(s), " ", "_") }
	var b strings.Builder
	fmt.Fprintf(&b, "# written by creasewing\nname = %s\nsheet = %.4fx%.4f\ngsm = %g\nelevator = %.3f\n", safe(d.Name), math.Sqrt(d.SheetMM2), math.Sqrt(d.SheetMM2), d.GSM, d.Elevator)
	for _, s := range d.Surfaces {
		fmt.Fprintf(&b, "\nsurface %s\n  root_le = %g\n  root_chord = %g\n  tip_le = %g\n  tip_chord = %g\n  semispan = %g\n  z = %g\n  dihedral = %g\n  incidence = %g\n  layers = %g\n  elevator = %g\nend\n",
			label(s.Name), s.RootLE, s.RootChord, s.TipLE, s.TipChord, s.Semispan, s.Z, s.Dihedral, s.Incidence, s.Layers, s.ElevatorFrac)
	}
	for _, m := range d.Masses {
		fmt.Fprintf(&b, "\nballast %s\n  mass = %.3f\n  x = %.2f\nend\n", label(m.Name), m.Grams, m.X)
	}
	l := d.Launch
	fmt.Fprintf(&b, "\nlaunch\n  speed = %g\n  angle = %.2f\n  aoa = %g\n  height = %g\n  pitch_rate = %g\nend\n", l.Speed, l.Angle, l.AoA, l.Height, l.PitchRate)
	_, err := io.WriteString(w, b.String())
	return err
}
