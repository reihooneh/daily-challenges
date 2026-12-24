// Package terrain turns a scenario's rasters into a walking surface: which
// cells can be entered, how fast a person walks between neighbours (Tobler's
// hiking function, which is direction dependent, times a land-cover factor),
// the shortest walking time from the last-seen point (Dijkstra), and the
// search segments with their areas and effective sweep widths.
package terrain

import (
	"container/heap"
	"math"

	"github.com/reihooneh/daily-challenges/seekfold/internal/scenario"
)

// Dirs are the 8 neighbour offsets in a fixed order.
var Dirs = [8][2]int{{1, 0}, {1, 1}, {0, 1}, {-1, 1}, {-1, 0}, {-1, -1}, {0, -1}, {1, -1}}

// FlatTobler is Tobler's speed on flat ground, 6·exp(-3.5·0.05) km/h.
var FlatTobler = 6 * math.Exp(-3.5*0.05)

// CoverFactor is the walking speed on each cover relative to a good track.
// Values follow the off-path penalties used in Tobler-based mobility models
// (for example Imhof 1950 and the "walking on trails vs off" factor 0.6);
// they are inputs to the model, not measurements.
var CoverFactor = map[byte]float64{
	scenario.Track:  1.0,
	scenario.Open:   0.8,
	scenario.Forest: 0.5,
	scenario.Scrub:  0.35,
}

// MaxSlope above which a step is treated as a cliff (about 50 degrees).
const MaxSlope = 1.2

type Grid struct {
	W, H     int
	Cell     float64 // metres
	Elev     []float64
	Cover    []byte
	Pass     []bool
	Seg      []int // segment index or -1
	SegNames []string
	SegCells [][]int
	SegArea  []float64 // m^2
}

// ToblerKmh is Tobler's hiking function for a signed slope dh/dx.
func ToblerKmh(slope float64) float64 { return 6 * math.Exp(-3.5*math.Abs(slope+0.05)) }

// FromScenario builds the grid.
func FromScenario(s *scenario.Scenario) *Grid {
	W, H := s.W, s.H
	g := &Grid{W: W, H: H, Cell: s.CellSize, Elev: make([]float64, W*H),
		Cover: make([]byte, W*H), Pass: make([]bool, W*H), Seg: make([]int, W*H),
		SegNames: append([]string(nil), s.SegNames...)}
	idx := map[byte]int{}
	for i, n := range g.SegNames {
		idx[n[0]] = i
	}
	g.SegCells = make([][]int, len(g.SegNames))
	g.SegArea = make([]float64, len(g.SegNames))
	for y := 0; y < H; y++ {
		for x := 0; x < W; x++ {
			i := y*W + x
			g.Elev[i] = s.Elevation[y][x]
			c := s.Landcover[y][x]
			g.Cover[i] = c
			g.Pass[i] = c != scenario.Water && c != scenario.Cliff
			g.Seg[i] = -1
			if sc := s.Segments[y][x]; sc != '-' {
				k := idx[sc]
				g.Seg[i] = k
				g.SegCells[k] = append(g.SegCells[k], i)
				g.SegArea[k] += g.Cell * g.Cell
			}
		}
	}
	return g
}

// Neighbour returns the index of the neighbour in direction d, or -1 when it
// lies outside the map.
func (g *Grid) Neighbour(i, d int) int {
	x, y := i%g.W+Dirs[d][0], i/g.W+Dirs[d][1]
	if x < 0 || y < 0 || x >= g.W || y >= g.H {
		return -1
	}
	return y*g.W + x
}

// StepDist is the length of a step in direction d in metres.
func (g *Grid) StepDist(d int) float64 {
	if d%2 == 1 {
		return g.Cell * math.Sqrt2
	}
	return g.Cell
}

// StepSpeed is the walking speed in km/h from i to j (j may be -1, meaning
// off the map, treated as flat ground of i's cover). Zero means impassable.
func (g *Grid) StepSpeed(i, j, d int) float64 {
	if !g.Pass[i] {
		return 0
	}
	if j < 0 {
		return FlatTobler * CoverFactor[g.Cover[i]]
	}
	if !g.Pass[j] {
		return 0
	}
	slope := (g.Elev[j] - g.Elev[i]) / g.StepDist(d)
	if math.Abs(slope) > MaxSlope {
		return 0
	}
	cf := 0.5 * (CoverFactor[g.Cover[i]] + CoverFactor[g.Cover[j]])
	return ToblerKmh(slope) * cf
}

// TravelHours returns the shortest walking time in hours from the source
// cell to every cell (Dijkstra over the 8-neighbour graph with Tobler times;
// +Inf where unreachable).
func (g *Grid) TravelHours(src int) []float64 {
	n := g.W * g.H
	dist := make([]float64, n)
	for i := range dist {
		dist[i] = math.Inf(1)
	}
	dist[src] = 0
	pq := &pqueue{{src, 0}}
	for pq.Len() > 0 {
		it := heap.Pop(pq).(item)
		if it.d > dist[it.i] {
			continue
		}
		for d := 0; d < 8; d++ {
			j := g.Neighbour(it.i, d)
			if j < 0 {
				continue
			}
			v := g.StepSpeed(it.i, j, d)
			if v <= 0 {
				continue
			}
			nd := it.d + g.StepDist(d)/1000/v
			if nd < dist[j] {
				dist[j] = nd
				heap.Push(pq, item{j, nd})
			}
		}
	}
	return dist
}

type item struct {
	i int
	d float64
}
type pqueue []item

func (p pqueue) Len() int            { return len(p) }
func (p pqueue) Less(a, b int) bool  { return p[a].d < p[b].d }
func (p pqueue) Swap(a, b int)       { p[a], p[b] = p[b], p[a] }
func (p *pqueue) Push(x interface{}) { *p = append(*p, x.(item)) }
func (p *pqueue) Pop() interface{} {
	o := *p
	it := o[len(o)-1]
	*p = o[:len(o)-1]
	return it
}

// SegmentRates returns, for every segment, the coverage added per
// searcher-hour: r = W·v/A (Koopman's random-search coverage), where W is the
// area-weighted effective sweep width of the passable cells in the segment.
// Impassable cells are not searched and do not count towards the area.
func (g *Grid) SegmentRates(sweep map[string]float64, searcherKmh float64) []float64 {
	r := make([]float64, len(g.SegNames))
	for k, cells := range g.SegCells {
		area, wsum := 0.0, 0.0
		for _, i := range cells {
			if !g.Pass[i] {
				continue
			}
			area += g.Cell * g.Cell
			wsum += sweep[scenario.CoverName[g.Cover[i]]]
		}
		if area == 0 {
			continue
		}
		cnt := area / (g.Cell * g.Cell)
		w := wsum / cnt
		r[k] = w * searcherKmh * 1000 / area
	}
	return r
}

// PassableArea is the searchable area of each segment in m^2.
func (g *Grid) PassableArea(k int) float64 {
	a := 0.0
	for _, i := range g.SegCells[k] {
		if g.Pass[i] {
			a += g.Cell * g.Cell
		}
	}
	return a
}
