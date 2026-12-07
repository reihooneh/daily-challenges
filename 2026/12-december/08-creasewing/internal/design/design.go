// Package design reads a paper aeroplane description (.plane file) and
// works out its mass properties. Every number is range-checked and every
// file is size-capped, because the input is untrusted text.
package design

import (
	"bufio"
	"errors"
	"fmt"
	"io"
	"math"
	"os"
	"strconv"
	"strings"
)

// Limits on untrusted input.
const (
	MaxFileBytes   = 64 << 10
	MaxLines       = 2000
	MaxLineLen     = 256
	MaxSurfaces    = 4
	MaxMasses      = 8
	maxNameRunes   = 60
	gravity        = 9.81
	defaultGSM     = 80
	defaultSheetMM = 210 * 297
)

// Surface is one lifting surface, mirrored about the centre line.
// Lengths are in millimetres, angles in degrees, x measured back from the nose.
type Surface struct {
	Name         string
	RootLE       float64
	RootChord    float64
	TipLE        float64
	TipChord     float64
	Semispan     float64
	Z            float64
	Dihedral     float64
	Incidence    float64
	Layers       float64
	ElevatorFrac float64 // fraction of chord that can be bent up as an elevator
}

// PointMass is a paper clip, tape or the folded keel.
type PointMass struct {
	Name  string
	Grams float64
	X     float64 // mm from nose
}

// Launch describes the throw.
type Launch struct {
	Speed     float64 // m/s
	Angle     float64 // flight-path angle, deg (positive up)
	AoA       float64 // attitude above the flight path at release, deg
	Height    float64 // m
	PitchRate float64 // deg/s, nose up positive
}

// Design is a whole aeroplane.
type Design struct {
	Name     string
	GSM      float64 // paper grammage, g/m²
	SheetMM2 float64 // sheet area, for the mass sanity warning
	Surfaces []Surface
	Masses   []PointMass
	Launch   Launch
	Elevator float64 // up-elevator bend, deg
	Warnings []string
}

// MassProps are SI mass properties.
type MassProps struct {
	Mass float64 // kg
	XCG  float64 // m from nose
	Iyy  float64 // kg·m² about the CG (pitch)
}

type rangeSpec struct{ lo, hi float64 }

var surfaceKeys = map[string]rangeSpec{
	"root_le": {-500, 1000}, "root_chord": {5, 1000}, "tip_le": {-500, 1500},
	"tip_chord": {0, 1000}, "semispan": {5, 1000}, "z": {-200, 200},
	"dihedral": {-45, 45}, "incidence": {-15, 15}, "layers": {1, 16}, "elevator": {0, 0.5},
}
var massKeys = map[string]rangeSpec{"mass": {0, 50}, "x": {-100, 1500}}
var launchKeys = map[string]rangeSpec{
	"speed": {0.5, 30}, "angle": {-60, 80}, "aoa": {-20, 30}, "height": {0, 20}, "pitch_rate": {-1000, 1000},
}
var topKeys = map[string]rangeSpec{"gsm": {20, 300}, "elevator": {-20, 30}}

// LoadFile reads a design from a regular file of bounded size.
func LoadFile(path string) (*Design, error) {
	info, err := os.Lstat(path)
	if err != nil {
		return nil, err
	}
	if !info.Mode().IsRegular() {
		return nil, fmt.Errorf("%s: not a regular file", path)
	}
	if info.Size() > MaxFileBytes {
		return nil, fmt.Errorf("%s: file larger than %d bytes", path, MaxFileBytes)
	}
	f, err := os.Open(path)
	if err != nil {
		return nil, err
	}
	defer f.Close()
	return Parse(f)
}

// Parse reads a design from r.
func Parse(r io.Reader) (*Design, error) {
	d := &Design{Name: "unnamed", GSM: defaultGSM, SheetMM2: defaultSheetMM,
		Launch: Launch{Speed: 6, Angle: 0, Height: 1.6}}
	sc := bufio.NewScanner(io.LimitReader(r, MaxFileBytes+1))
	sc.Buffer(make([]byte, 0, 128), MaxLineLen+2)
	var (
		block    string
		cur      *Surface
		curMass  *PointMass
		lineNo   int
		total    int
		seenLaun bool
	)
	fail := func(format string, a ...any) error {
		return fmt.Errorf("line %d: %s", lineNo, fmt.Sprintf(format, a...))
	}
	for sc.Scan() {
		lineNo++
		total += len(sc.Bytes()) + 1
		if total > MaxFileBytes {
			return nil, errors.New("design larger than 64 KiB")
		}
		if lineNo > MaxLines {
			return nil, fmt.Errorf("more than %d lines", MaxLines)
		}
		line := sc.Text()
		if i := strings.IndexByte(line, '#'); i >= 0 {
			line = line[:i]
		}
		line = strings.TrimSpace(line)
		if line == "" {
			continue
		}
		if !isPrintable(line) {
			return nil, fail("control characters are not allowed")
		}
		fields := strings.Fields(line)
		if block == "" && len(fields) <= 2 && !strings.Contains(line, "=") {
			label := ""
			if len(fields) == 2 {
				label = fields[1]
			}
			switch fields[0] {
			case "surface":
				if len(d.Surfaces) >= MaxSurfaces {
					return nil, fail("at most %d surfaces", MaxSurfaces)
				}
				d.Surfaces = append(d.Surfaces, Surface{Name: cleanName(label, "surface"), Layers: 1, TipLE: math.NaN(), TipChord: math.NaN()})
				cur = &d.Surfaces[len(d.Surfaces)-1]
			case "ballast":
				if len(d.Masses) >= MaxMasses {
					return nil, fail("at most %d ballast items", MaxMasses)
				}
				d.Masses = append(d.Masses, PointMass{Name: cleanName(label, "ballast"), X: math.NaN()})
				curMass = &d.Masses[len(d.Masses)-1]
			case "launch":
				if seenLaun {
					return nil, fail("launch given twice")
				}
				seenLaun = true
			default:
				return nil, fail("unknown block %q", fields[0])
			}
			block = fields[0]
			continue
		}
		if line == "end" {
			if block == "" {
				return nil, fail("'end' without a block")
			}
			block, cur, curMass = "", nil, nil
			continue
		}
		key, val, ok := strings.Cut(line, "=")
		if !ok {
			return nil, fail("expected key = value")
		}
		key = strings.ToLower(strings.TrimSpace(key))
		val = strings.TrimSpace(val)
		if block == "" && key == "name" {
			d.Name = cleanName(val, "unnamed")
			continue
		}
		if block == "" && key == "sheet" {
			a, err := sheetArea(val)
			if err != nil {
				return nil, fail("%v", err)
			}
			d.SheetMM2 = a
			continue
		}
		table := topKeys
		switch block {
		case "surface":
			table = surfaceKeys
		case "ballast":
			table = massKeys
		case "launch":
			table = launchKeys
		}
		rs, known := table[key]
		if !known {
			return nil, fail("unknown key %q", key)
		}
		v, err := strconv.ParseFloat(val, 64)
		if err != nil || math.IsNaN(v) || math.IsInf(v, 0) {
			return nil, fail("%s: %q is not a finite number", key, val)
		}
		if v < rs.lo || v > rs.hi {
			return nil, fail("%s = %g is outside [%g, %g]", key, v, rs.lo, rs.hi)
		}
		switch block {
		case "":
			if key == "gsm" {
				d.GSM = v
			} else {
				d.Elevator = v
			}
		case "surface":
			setSurface(cur, key, v)
		case "ballast":
			if key == "mass" {
				curMass.Grams = v
			} else {
				curMass.X = v
			}
		case "launch":
			setLaunch(&d.Launch, key, v)
		}
	}
	if err := sc.Err(); err != nil {
		return nil, fmt.Errorf("line %d: %v", lineNo+1, err)
	}
	if block != "" {
		return nil, fmt.Errorf("block %q is missing 'end'", block)
	}
	if err := d.Validate(); err != nil {
		return nil, err
	}
	return d, nil
}

func setSurface(s *Surface, key string, v float64) {
	switch key {
	case "root_le":
		s.RootLE = v
	case "root_chord":
		s.RootChord = v
	case "tip_le":
		s.TipLE = v
	case "tip_chord":
		s.TipChord = v
	case "semispan":
		s.Semispan = v
	case "z":
		s.Z = v
	case "dihedral":
		s.Dihedral = v
	case "incidence":
		s.Incidence = v
	case "layers":
		s.Layers = v
	case "elevator":
		s.ElevatorFrac = v
	}
}

func setLaunch(l *Launch, key string, v float64) {
	switch key {
	case "speed":
		l.Speed = v
	case "angle":
		l.Angle = v
	case "aoa":
		l.AoA = v
	case "height":
		l.Height = v
	case "pitch_rate":
		l.PitchRate = v
	}
}

// Validate checks cross-field rules and fills in defaults. It is called by
// Parse and again by anything that edits a design (the optimiser).
func (d *Design) Validate() error {
	if len(d.Surfaces) == 0 {
		return errors.New("design has no lifting surface")
	}
	d.Warnings = d.Warnings[:0]
	for i := range d.Surfaces {
		s := &d.Surfaces[i]
		if s.RootChord <= 0 || s.Semispan <= 0 {
			return fmt.Errorf("surface %s needs root_chord and semispan", s.Name)
		}
		if math.IsNaN(s.TipLE) {
			s.TipLE = s.RootLE
		}
		if math.IsNaN(s.TipChord) {
			s.TipChord = s.RootChord
		}
		if s.TipChord <= 0 {
			s.TipChord = 0.02 * s.RootChord // a pointed tip still needs a panel
		}
		if s.TipChord > 4*s.RootChord {
			return fmt.Errorf("surface %s: tip chord more than 4x the root chord", s.Name)
		}
	}
	for i := range d.Masses {
		if math.IsNaN(d.Masses[i].X) {
			return fmt.Errorf("ballast %s needs x", d.Masses[i].Name)
		}
	}
	paper := 0.0
	for _, s := range d.Surfaces {
		paper += 2 * s.Area() * s.Layers
	}
	if r := paper / d.SheetMM2; r < 0.5 || r > 1.6 {
		d.Warnings = append(d.Warnings, fmt.Sprintf(
			"surfaces × layers use %.0f%% of the sheet: check the layer counts", 100*r))
	}
	return nil
}

// Area of one half of the surface in mm².
func (s Surface) Area() float64 { return 0.5 * (s.RootChord + s.TipChord) * s.Semispan }

// Centroid x of one half in mm (trapezoid with swept leading edge).
func (s Surface) CentroidX() float64 {
	cr, ct, dx := s.RootChord, s.TipChord, s.TipLE-s.RootLE
	// Integrate x over the trapezoid: chord c(η) and leading edge x(η) linear in η.
	num := 0.0
	den := 0.0
	const n = 64
	for i := 0; i < n; i++ {
		eta := (float64(i) + 0.5) / n
		c := cr + (ct-cr)*eta
		le := s.RootLE + dx*eta
		num += c * (le + c/2)
		den += c
	}
	return num / den
}

// Mass computes mass, CG and pitch inertia from paper area, layers and ballast.
func (d *Design) Mass() MassProps {
	type pm struct{ m, x, ix float64 } // ix: own inertia about its centroid
	var items []pm
	for _, s := range d.Surfaces {
		// Slice each half into chordwise strips so the inertia is right.
		const n = 24
		for i := 0; i < n; i++ {
			eta := (float64(i) + 0.5) / n
			c := (s.RootChord + (s.TipChord-s.RootChord)*eta) * 1e-3
			le := (s.RootLE + (s.TipLE-s.RootLE)*eta) * 1e-3
			area := c * s.Semispan * 1e-3 / n
			m := 2 * area * s.Layers * d.GSM * 1e-3
			items = append(items, pm{m, le + c/2, m * c * c / 12})
		}
	}
	for _, b := range d.Masses {
		items = append(items, pm{b.Grams * 1e-3, b.X * 1e-3, 0})
	}
	var mp MassProps
	for _, it := range items {
		mp.Mass += it.m
		mp.XCG += it.m * it.x
	}
	mp.XCG /= mp.Mass
	for _, it := range items {
		dx := it.x - mp.XCG
		mp.Iyy += it.m*dx*dx + it.ix
	}
	return mp
}

// Weight in newtons.
func (m MassProps) Weight() float64 { return m.Mass * gravity }

// Clone returns a deep copy, so optimisers can edit freely.
func (d *Design) Clone() *Design {
	c := *d
	c.Surfaces = append([]Surface(nil), d.Surfaces...)
	c.Masses = append([]PointMass(nil), d.Masses...)
	c.Warnings = append([]string(nil), d.Warnings...)
	return &c
}

func sheetArea(v string) (float64, error) {
	switch strings.ToLower(v) {
	case "a4":
		return 210 * 297, nil
	case "letter":
		return 215.9 * 279.4, nil
	case "a5":
		return 148 * 210, nil
	}
	w, h, ok := strings.Cut(strings.ToLower(v), "x")
	if !ok {
		return 0, fmt.Errorf("sheet must be A4, A5, letter or WxH in mm")
	}
	a, e1 := strconv.ParseFloat(strings.TrimSpace(w), 64)
	b, e2 := strconv.ParseFloat(strings.TrimSpace(h), 64)
	if e1 != nil || e2 != nil || !(a >= 20 && a <= 2000 && b >= 20 && b <= 2000) {
		return 0, fmt.Errorf("sheet size must be two numbers between 20 and 2000 mm")
	}
	return a * b, nil
}

func isPrintable(s string) bool {
	for _, r := range s {
		if r < 0x20 && r != '\t' || r == 0x7f {
			return false
		}
	}
	return true
}

func cleanName(s, def string) string {
	s = strings.TrimSpace(s)
	r := []rune(s)
	if len(r) > maxNameRunes {
		r = r[:maxNameRunes]
	}
	if len(r) == 0 {
		return def
	}
	return string(r)
}
