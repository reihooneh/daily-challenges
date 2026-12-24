// Package scenario reads and validates a search scenario: the terrain, the
// search segments, where the missing person was last seen, what is believed
// about how they move, the searches already done, the clues found, and the
// resources available for the next periods. Every number is bounded so that
// the rest of the program can trust it.
package scenario

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"math"
	"os"
	"sort"
	"strings"
)

// Hard limits. They keep memory and run time bounded for any input.
const (
	MaxFileBytes  = 2 << 20 // 2 MiB
	MinSide       = 3
	MaxSide       = 96
	MaxSegments   = 62
	MaxSearches   = 200
	MaxClues      = 50
	MaxPeriods    = 16
	MaxHorizonH   = 240.0
	MaxHypotheses = 15
	Tick          = 0.25 // hours: the time resolution of every event
)

// Strategy names understood in a profile (Koester's lost-person strategies,
// reduced to the ones that can be written as movement preferences).
var StrategyNames = []string{"random", "route", "outward", "uphill", "stay"}

// Cover codes for the landcover rows.
const (
	Open   = '.'
	Forest = 'f'
	Scrub  = 's'
	Track  = 't'
	Water  = 'w'
	Cliff  = '#'
)

// CoverName maps a cover code to the key used in sweepWidth.
var CoverName = map[byte]string{Open: "open", Forest: "forest", Scrub: "scrub", Track: "track"}

type IPP struct {
	X     int     `json:"x"`
	Y     int     `json:"y"`
	Sigma float64 `json:"sigma"`
}

type Profile struct {
	Strategies     map[string]float64 `json:"strategies"`
	SpeedKmh       float64            `json:"speedKmh"`
	SpeedFactors   []float64          `json:"speedFactors"`
	SpeedWeights   []float64          `json:"speedWeights"`
	StopShape      float64            `json:"stopShape"`
	StopScaleHours float64            `json:"stopScaleHours"`
}

// Search is a sortie already flown or walked. Either Effort (searcher-hours,
// turned into coverage with the segment's sweep width) or POD (the team's own
// estimate of probability of detection) is given.
type Search struct {
	Segment string  `json:"segment"`
	Hour    float64 `json:"hour"`
	Effort  float64 `json:"effort,omitempty"`
	POD     float64 `json:"pod,omitempty"`
}

// Clue is something found at a place and time: a footprint, a dropped item, a
// sighting. LR is how many times more likely the clue is if the person was
// near it than if they were elsewhere (below 1 for evidence against).
type Clue struct {
	X     int     `json:"x"`
	Y     int     `json:"y"`
	Hour  float64 `json:"hour"`
	Sigma float64 `json:"sigma"`
	LR    float64 `json:"lr"`
	Note  string  `json:"note,omitempty"`
}

type Plan struct {
	Periods          int                `json:"periods"`
	PeriodHours      float64            `json:"periodHours"`
	Effort           []float64          `json:"effort"`
	SearcherSpeedKmh float64            `json:"searcherSpeedKmh"`
	SweepWidth       map[string]float64 `json:"sweepWidth"`
	SegmentCap       float64            `json:"segmentCap"`
}

type Scenario struct {
	Name               string      `json:"name"`
	CellSize           float64     `json:"cellSize"`
	Elevation          [][]float64 `json:"elevation"`
	Landcover          []string    `json:"landcover"`
	Segments           []string    `json:"segments"`
	IPP                IPP         `json:"ipp"`
	HoursSinceLastSeen float64     `json:"hoursSinceLastSeen"`
	Profile            Profile     `json:"profile"`
	Searches           []Search    `json:"searches"`
	Clues              []Clue      `json:"clues"`
	Plan               Plan        `json:"plan"`

	// Derived by Validate.
	W, H     int      `json:"-"`
	SegNames []string `json:"-"`
}

// Load reads a scenario from a regular file no larger than MaxFileBytes.
func Load(path string) (*Scenario, error) {
	fi, err := os.Lstat(path)
	if err != nil {
		return nil, err
	}
	if !fi.Mode().IsRegular() {
		return nil, fmt.Errorf("%s: not a regular file", path)
	}
	if fi.Size() > MaxFileBytes {
		return nil, fmt.Errorf("%s: larger than %d bytes", path, MaxFileBytes)
	}
	f, err := os.Open(path)
	if err != nil {
		return nil, err
	}
	defer f.Close()
	data, err := io.ReadAll(io.LimitReader(f, MaxFileBytes+1))
	if err != nil {
		return nil, err
	}
	return Parse(data)
}

// Parse decodes and validates a scenario. Unknown fields and trailing data
// are refused so that a typo cannot silently drop a search from the record.
func Parse(data []byte) (*Scenario, error) {
	if len(data) > MaxFileBytes {
		return nil, errors.New("scenario too large")
	}
	dec := json.NewDecoder(bytes.NewReader(data))
	dec.DisallowUnknownFields()
	var s Scenario
	if err := dec.Decode(&s); err != nil {
		return nil, fmt.Errorf("json: %w", err)
	}
	if dec.More() {
		return nil, errors.New("json: trailing data after scenario")
	}
	if _, err := dec.Token(); err != io.EOF {
		return nil, errors.New("json: trailing data after scenario")
	}
	if err := s.Validate(); err != nil {
		return nil, err
	}
	return &s, nil
}

func finite(x float64) bool { return !math.IsNaN(x) && !math.IsInf(x, 0) }

func inRange(name string, x, lo, hi float64) error {
	if !finite(x) || x < lo || x > hi {
		return fmt.Errorf("%s = %v, must be in [%v, %v]", name, x, lo, hi)
	}
	return nil
}

// OnTick reports whether an hour value lies on the 15-minute grid.
func OnTick(h float64) bool {
	q := h / Tick
	return math.Abs(q-math.Round(q)) < 1e-9
}

// Validate checks every field and fills in derived values.
func (s *Scenario) Validate() error {
	if len(s.Name) > 120 {
		return errors.New("name longer than 120 characters")
	}
	if err := inRange("cellSize", s.CellSize, 5, 500); err != nil {
		return err
	}
	H := len(s.Elevation)
	if H < MinSide || H > MaxSide {
		return fmt.Errorf("elevation has %d rows, must be %d..%d", H, MinSide, MaxSide)
	}
	W := len(s.Elevation[0])
	if W < MinSide || W > MaxSide {
		return fmt.Errorf("elevation has %d columns, must be %d..%d", W, MinSide, MaxSide)
	}
	for y, row := range s.Elevation {
		if len(row) != W {
			return fmt.Errorf("elevation row %d has %d values, want %d", y, len(row), W)
		}
		for x, v := range row {
			if err := inRange(fmt.Sprintf("elevation[%d][%d]", y, x), v, -500, 9000); err != nil {
				return err
			}
		}
	}
	if len(s.Landcover) != H || len(s.Segments) != H {
		return fmt.Errorf("landcover and segments need %d rows each", H)
	}
	segSet := map[string]bool{}
	passable := 0
	for y := 0; y < H; y++ {
		lc, sg := s.Landcover[y], s.Segments[y]
		if len(lc) != W || len(sg) != W {
			return fmt.Errorf("row %d of landcover or segments is not %d characters", y, W)
		}
		for x := 0; x < W; x++ {
			c := lc[x]
			switch c {
			case Open, Forest, Scrub, Track:
				passable++
			case Water, Cliff:
			default:
				return fmt.Errorf("landcover[%d][%d] = %q: use . f s t w #", y, x, c)
			}
			g := sg[x]
			switch {
			case g == '-':
			case g >= 'A' && g <= 'Z', g >= 'a' && g <= 'z', g >= '0' && g <= '9':
				segSet[string(g)] = true
			default:
				return fmt.Errorf("segments[%d][%d] = %q: use letters, digits or -", y, x, g)
			}
		}
	}
	if passable == 0 {
		return errors.New("no passable cell")
	}
	if len(segSet) == 0 {
		return errors.New("no search segment")
	}
	s.W, s.H = W, H
	s.SegNames = s.SegNames[:0]
	for k := range segSet {
		s.SegNames = append(s.SegNames, k)
	}
	sort.Strings(s.SegNames)

	if s.IPP.X < 0 || s.IPP.X >= W || s.IPP.Y < 0 || s.IPP.Y >= H {
		return errors.New("ipp outside the map")
	}
	if c := s.Landcover[s.IPP.Y][s.IPP.X]; c == Water || c == Cliff {
		return errors.New("ipp is on an impassable cell")
	}
	if err := inRange("ipp.sigma", s.IPP.Sigma, 0, 10); err != nil {
		return err
	}
	if err := inRange("hoursSinceLastSeen", s.HoursSinceLastSeen, 0, 72); err != nil {
		return err
	}
	if !OnTick(s.HoursSinceLastSeen) {
		return errors.New("hoursSinceLastSeen must be a multiple of 0.25")
	}
	if err := s.validateProfile(); err != nil {
		return err
	}
	if len(s.Searches) > MaxSearches {
		return fmt.Errorf("more than %d searches", MaxSearches)
	}
	for i, q := range s.Searches {
		if !segSet[q.Segment] {
			return fmt.Errorf("search %d: unknown segment %q", i, q.Segment)
		}
		if err := inRange(fmt.Sprintf("search %d hour", i), q.Hour, 0, s.HoursSinceLastSeen); err != nil {
			return err
		}
		if !OnTick(q.Hour) {
			return fmt.Errorf("search %d: hour must be a multiple of 0.25", i)
		}
		if err := inRange(fmt.Sprintf("search %d effort", i), q.Effort, 0, 1000); err != nil {
			return err
		}
		if err := inRange(fmt.Sprintf("search %d pod", i), q.POD, 0, 0.99); err != nil {
			return err
		}
		if (q.Effort > 0) == (q.POD > 0) {
			return fmt.Errorf("search %d: give exactly one of effort or pod", i)
		}
	}
	if len(s.Clues) > MaxClues {
		return fmt.Errorf("more than %d clues", MaxClues)
	}
	for i, c := range s.Clues {
		if c.X < 0 || c.X >= W || c.Y < 0 || c.Y >= H {
			return fmt.Errorf("clue %d outside the map", i)
		}
		if err := inRange(fmt.Sprintf("clue %d hour", i), c.Hour, 0, s.HoursSinceLastSeen); err != nil {
			return err
		}
		if !OnTick(c.Hour) {
			return fmt.Errorf("clue %d: hour must be a multiple of 0.25", i)
		}
		if err := inRange(fmt.Sprintf("clue %d sigma", i), c.Sigma, 0.5, 20); err != nil {
			return err
		}
		if err := inRange(fmt.Sprintf("clue %d lr", i), c.LR, 0, 1000); err != nil {
			return err
		}
		if len(c.Note) > 200 {
			return fmt.Errorf("clue %d note longer than 200 characters", i)
		}
	}
	return s.validatePlan()
}

func (s *Scenario) validateProfile() error {
	p := &s.Profile
	if len(p.Strategies) == 0 {
		return errors.New("profile.strategies is empty")
	}
	sum := 0.0
	for k, w := range p.Strategies {
		known := false
		for _, n := range StrategyNames {
			known = known || n == k
		}
		if !known {
			return fmt.Errorf("unknown strategy %q (use %s)", k, strings.Join(StrategyNames, ", "))
		}
		if err := inRange("strategy weight "+k, w, 0, 1000); err != nil {
			return err
		}
		sum += w
	}
	if sum <= 0 {
		return errors.New("strategy weights sum to zero")
	}
	if err := inRange("profile.speedKmh", p.SpeedKmh, 0.1, 8); err != nil {
		return err
	}
	if len(p.SpeedFactors) == 0 {
		p.SpeedFactors = []float64{1}
	}
	if len(p.SpeedFactors) > 3 {
		return errors.New("at most 3 speedFactors")
	}
	if len(p.SpeedWeights) == 0 {
		for range p.SpeedFactors {
			p.SpeedWeights = append(p.SpeedWeights, 1)
		}
	}
	if len(p.SpeedWeights) != len(p.SpeedFactors) {
		return errors.New("speedWeights must match speedFactors")
	}
	ws := 0.0
	for i := range p.SpeedFactors {
		if err := inRange("speedFactor", p.SpeedFactors[i], 0.2, 3); err != nil {
			return err
		}
		if err := inRange("speedWeight", p.SpeedWeights[i], 0, 1000); err != nil {
			return err
		}
		ws += p.SpeedWeights[i]
	}
	if ws <= 0 {
		return errors.New("speedWeights sum to zero")
	}
	if err := inRange("profile.stopShape", p.StopShape, 0.3, 5); err != nil {
		return err
	}
	return inRange("profile.stopScaleHours", p.StopScaleHours, 0.25, 200)
}

func (s *Scenario) validatePlan() error {
	p := &s.Plan
	if p.Periods < 1 || p.Periods > MaxPeriods {
		return fmt.Errorf("plan.periods must be 1..%d", MaxPeriods)
	}
	if err := inRange("plan.periodHours", p.PeriodHours, Tick, 12); err != nil {
		return err
	}
	if !OnTick(p.PeriodHours) {
		return errors.New("plan.periodHours must be a multiple of 0.25")
	}
	if s.HoursSinceLastSeen+float64(p.Periods)*p.PeriodHours > MaxHorizonH {
		return fmt.Errorf("planning horizon beyond %v hours", MaxHorizonH)
	}
	if len(p.Effort) != p.Periods {
		return errors.New("plan.effort needs one value per period")
	}
	for i, e := range p.Effort {
		if err := inRange(fmt.Sprintf("plan.effort[%d]", i), e, 0, 2000); err != nil {
			return err
		}
	}
	if err := inRange("plan.searcherSpeedKmh", p.SearcherSpeedKmh, 0.2, 6); err != nil {
		return err
	}
	for _, k := range []string{"open", "forest", "scrub", "track"} {
		v, ok := p.SweepWidth[k]
		if !ok {
			return fmt.Errorf("plan.sweepWidth.%s missing", k)
		}
		if err := inRange("plan.sweepWidth."+k, v, 0, 500); err != nil {
			return err
		}
	}
	if len(p.SweepWidth) != 4 {
		return errors.New("plan.sweepWidth takes exactly open, forest, scrub, track")
	}
	return inRange("plan.segmentCap", p.SegmentCap, 0, 2000)
}

// Hypotheses returns the number of (strategy, speed) hypotheses.
func (s *Scenario) Hypotheses() int {
	n := 0
	for _, w := range s.Profile.Strategies {
		if w > 0 {
			n++
		}
	}
	return n * len(s.Profile.SpeedFactors)
}
