package terrain

import (
	"math"
	"strings"
	"testing"

	"github.com/reihooneh/daily-challenges/seekfold/internal/scenario"
)

func grid(side int, cover func(x, y int) byte, elev func(x, y int) float64) *Grid {
	s := &scenario.Scenario{CellSize: 40, IPP: scenario.IPP{X: 0, Y: 0}, HoursSinceLastSeen: 1,
		Profile: scenario.Profile{Strategies: map[string]float64{"random": 1}, SpeedKmh: 2, StopShape: 1, StopScaleHours: 1},
		Plan: scenario.Plan{Periods: 1, PeriodHours: 1, Effort: []float64{1}, SearcherSpeedKmh: 1,
			SweepWidth: map[string]float64{"open": 40, "forest": 20, "scrub": 10, "track": 80}}}
	for y := 0; y < side; y++ {
		var lc strings.Builder
		row := make([]float64, side)
		for x := 0; x < side; x++ {
			lc.WriteByte(cover(x, y))
			row[x] = elev(x, y)
		}
		s.Elevation = append(s.Elevation, row)
		s.Landcover = append(s.Landcover, lc.String())
		s.Segments = append(s.Segments, strings.Repeat("A", side))
	}
	if err := s.Validate(); err != nil {
		panic(err)
	}
	return FromScenario(s)
}

func TestTobler(t *testing.T) {
	if math.Abs(ToblerKmh(-0.05)-6) > 1e-12 {
		t.Fatal("peak should be 6 km/h at a 5% descent")
	}
	if math.Abs(FlatTobler-5.0365) > 1e-3 {
		t.Fatalf("flat speed %v", FlatTobler)
	}
	if ToblerKmh(0.3) >= ToblerKmh(-0.3) {
		t.Fatal("uphill should be slower than the same downhill")
	}
}

// On flat open ground Dijkstra's 8-neighbour time is the octile distance
// over the open-ground speed.
func TestTravelHoursOctile(t *testing.T) {
	g := grid(9, func(x, y int) byte { return '.' }, func(x, y int) float64 { return 0 })
	tt := g.TravelHours(0)
	v := FlatTobler * CoverFactor['.']
	for i := range tt {
		dx, dy := float64(i%9), float64(i/9)
		oct := math.Max(dx, dy) - math.Min(dx, dy) + math.Sqrt2*math.Min(dx, dy)
		want := oct * 40 / 1000 / v
		if math.Abs(tt[i]-want) > 1e-12 {
			t.Fatalf("cell %d: %v want %v", i, tt[i], want)
		}
	}
}

func TestWaterAndCliffBlock(t *testing.T) {
	g := grid(7, func(x, y int) byte {
		if x == 3 {
			return 'w'
		}
		return '.'
	}, func(x, y int) float64 { return 0 })
	tt := g.TravelHours(0)
	if !math.IsInf(tt[6], 1) {
		t.Fatal("crossed water")
	}
	steep := grid(5, func(x, y int) byte { return '.' }, func(x, y int) float64 {
		if x >= 2 {
			return 100
		}
		return 0
	})
	if !math.IsInf(steep.TravelHours(0)[4], 1) {
		t.Fatal("climbed a 100 m step between 40 m cells")
	}
}

// Koopman coverage per searcher-hour: W v / A.
func TestSegmentRates(t *testing.T) {
	g := grid(5, func(x, y int) byte {
		if y == 4 {
			return 'w'
		}
		return '.'
	}, func(x, y int) float64 { return 0 })
	r := g.SegmentRates(map[string]float64{"open": 40, "forest": 20, "scrub": 10, "track": 80}, 2)
	area := 20.0 * 40 * 40
	want := 40 * 2000 / area
	if math.Abs(r[0]-want) > 1e-12 || g.PassableArea(0) != area {
		t.Fatalf("rate %v want %v", r[0], want)
	}
}
