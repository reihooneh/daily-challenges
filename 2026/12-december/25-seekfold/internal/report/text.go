// Package report prints maps, plans and studies as text, and writes a
// self-contained HTML report.
package report

import (
	"fmt"
	"io"
	"math"
	"sort"
	"strings"

	"github.com/reihooneh/daily-challenges/seekfold/internal/analysis"
	"github.com/reihooneh/daily-challenges/seekfold/internal/motion"
	"github.com/reihooneh/daily-challenges/seekfold/internal/scenario"
	"github.com/reihooneh/daily-challenges/seekfold/internal/search"
	"github.com/reihooneh/daily-challenges/seekfold/internal/synth"
	"github.com/reihooneh/daily-challenges/seekfold/internal/terrain"
)

// Bands are the highest-probability regions drawn on the text map, from the
// most to the least concentrated, with their characters.
var Bands = []struct {
	Frac float64
	Ch   byte
}{{0.1, '@'}, {0.25, '%'}, {0.5, '*'}, {0.75, '+'}, {0.9, ':'}, {0.99, '.'}}

// BandOf returns, for every cell, the index of the smallest band containing
// it, or -1.
func BandOf(p []float64) []int {
	b := make([]int, len(p))
	for i := range b {
		b[i] = -1
	}
	for k := len(Bands) - 1; k >= 0; k-- {
		mask, _ := analysis.HPD(p, Bands[k].Frac)
		for i, in := range mask {
			if in {
				b[i] = k
			}
		}
	}
	return b
}

// TextMap draws the probability map: '@' is the 10% region, '%' 25%, '*'
// 50%, '+' 75%, ':' 90%, '.' 99%; '~' water, '^' cliff, 'X' the last-seen
// point, '!' a clue.
func TextMap(w io.Writer, g *terrain.Grid, p []float64, ipp int, clues []scenario.Clue) {
	band := BandOf(p)
	clue := map[int]bool{}
	for _, c := range clues {
		clue[c.Y*g.W+c.X] = true
	}
	var hdr strings.Builder
	hdr.WriteString("     ")
	for x := 0; x < g.W; x++ {
		if x%10 == 0 {
			hdr.WriteString(fmt.Sprintf("%-10d", x))
		}
	}
	fmt.Fprintln(w, strings.TrimRight(hdr.String(), " "))
	for y := 0; y < g.H; y++ {
		var b strings.Builder
		fmt.Fprintf(&b, "%4d ", y)
		for x := 0; x < g.W; x++ {
			i := y*g.W + x
			switch {
			case i == ipp:
				b.WriteByte('X')
			case clue[i]:
				b.WriteByte('!')
			case g.Cover[i] == scenario.Water:
				b.WriteByte('~')
			case g.Cover[i] == scenario.Cliff:
				b.WriteByte('^')
			case band[i] >= 0:
				b.WriteByte(Bands[band[i]].Ch)
			case g.Cover[i] == scenario.Track:
				b.WriteByte('=')
			default:
				b.WriteByte(' ')
			}
		}
		fmt.Fprintln(w, strings.TrimRight(b.String(), " "))
	}
	fmt.Fprintln(w, "     @ 10%  % 25%  * 50%  + 75%  : 90%  . 99% of the probability · X last seen · ! clue · = track outside the 99% region · ~ water · ^ cliff")
}

// SegmentMap draws the segment letters next to nothing else.
func SegmentMap(w io.Writer, s *scenario.Scenario) {
	for y, row := range s.Segments {
		fmt.Fprintf(w, "%4d %s\n", y, row)
	}
}

// Summary prints headline numbers for a map.
func Summary(w io.Writer, g *terrain.Grid, p []float64, row float64) {
	cellKm2 := g.Cell * g.Cell / 1e6
	fmt.Fprintf(w, "Probability the person has left the mapped area: %.1f%%\n", 100*row)
	for _, f := range []float64{0.5, 0.9} {
		_, n := analysis.HPD(p, f)
		fmt.Fprintf(w, "Smallest area holding %2.0f%% of the in-map probability: %.2f km² (%d cells)\n", 100*f, float64(n)*cellKm2, n)
	}
}

// SegmentTable lists the segments by probability of area.
func SegmentTable(w io.Writer, g *terrain.Grid, p []float64, rates []float64, top int) {
	poa := analysis.SegmentPOA(g, p)
	idx := make([]int, len(poa))
	for i := range idx {
		idx[i] = i
	}
	sort.SliceStable(idx, func(a, b int) bool { return poa[idx[a]] > poa[idx[b]] })
	fmt.Fprintln(w, "Segment  POA     area km²  density %/km²  coverage per searcher-hour")
	for k, s := range idx {
		if k >= top {
			break
		}
		a := g.PassableArea(s) / 1e6
		dens := 0.0
		if a > 0 {
			dens = 100 * poa[s] / a
		}
		fmt.Fprintf(w, "  %-6s %5.1f%%  %8.3f  %13.1f  %.3f\n", g.SegNames[s], 100*poa[s], a, dens, rates[s])
	}
}

// Hypotheses prints the prior and posterior of every hypothesis.
func Hypotheses(w io.Writer, m *motion.Model, post []float64, miss []float64) {
	fmt.Fprintln(w, "Strategy  speed km/h  prior    posterior  miss if true")
	for k, h := range m.Hyps {
		ms := ""
		if miss != nil {
			ms = fmt.Sprintf("%5.1f%%", 100*miss[k])
		}
		fmt.Fprintf(w, "  %-8s %5.2f      %5.1f%%   %5.1f%%    %s\n", h.Strategy, h.Speed, 100*h.Prior, 100*post[k], ms)
	}
}

// Events prints the evidence each past event carried.
func Events(w io.Writer, log []motion.EventLog) {
	if len(log) == 0 {
		fmt.Fprintln(w, "No searches or clues recorded yet.")
		return
	}
	fmt.Fprintln(w, "Hour   event                                   likelihood")
	for _, e := range log {
		fmt.Fprintf(w, "  %5.2f %-40.40s %.3f\n", e.Hour, e.Label, e.Evidence)
	}
}

// Timeline prints a plan period by period with a POS bar.
func Timeline(w io.Writer, g *terrain.Grid, start float64, spec search.Spec, r *search.Result) {
	fmt.Fprintln(w, "Period  hours since seen  searcher-hours by segment (largest first)              cumulative POS")
	prev := 0.0
	for t := 0; t < spec.Periods; t++ {
		type kv struct {
			s string
			e float64
		}
		var parts []kv
		for s, e := range r.Effort[t] {
			if e > 0.05 {
				parts = append(parts, kv{g.SegNames[s], e})
			}
		}
		sort.SliceStable(parts, func(a, b int) bool { return parts[a].e > parts[b].e })
		var b strings.Builder
		for k, p := range parts {
			if k == 6 {
				fmt.Fprintf(&b, "+%d more", len(parts)-6)
				break
			}
			fmt.Fprintf(&b, "%s %.1f  ", p.s, p.e)
		}
		pos := r.CumPOS[t]
		bar := strings.Repeat("█", int(math.Round(40*prev))) + strings.Repeat("▒", int(math.Round(40*pos))-int(math.Round(40*prev)))
		fmt.Fprintf(w, "  %2d    %5.2f–%-5.2f      %-52.52s %5.1f%% %s\n", t+1,
			start+float64(t)*spec.PeriodHours, start+float64(t+1)*spec.PeriodHours, b.String(), 100*pos, bar)
		prev = pos
	}
}

// Compare prints the plans side by side.
func Compare(w io.Writer, names []string, rs []*search.Result) {
	fmt.Fprintln(w, "Planner                 POS by end   gain over uniform")
	base := rs[len(rs)-1].CumPOS[len(rs[len(rs)-1].CumPOS)-1]
	for k, r := range rs {
		pos := r.CumPOS[len(r.CumPOS)-1]
		fmt.Fprintf(w, "  %-22s %6.2f%%     %+6.2f points\n", names[k], 100*pos, 100*(pos-base))
	}
}

// Study prints a validation study.
func Study(w io.Writer, r synth.StudyResult) {
	fmt.Fprintf(w, "Synthetic searches: %d (person still on the map when planning: %d, walked off: %d)\n\n", r.N, r.InMap, r.LeftMap)
	fmt.Fprintln(w, "Map quality (MapScore, 1 = find cell ranked first, 0 = no better than a flat map)")
	fmt.Fprintf(w, "  Seekfold terrain + behaviour map   %.3f ± %.3f\n", synth.Mean(r.MapScore), synth.SE(r.MapScore))
	fmt.Fprintf(w, "  distance rings, same distances     %.3f ± %.3f\n", synth.Mean(r.RingScore), synth.SE(r.RingScore))
	d := make([]float64, len(r.MapScore))
	for i := range d {
		d[i] = r.MapScore[i] - r.RingScore[i]
	}
	fmt.Fprintf(w, "  paired difference                  %+.3f ± %.3f\n\n", synth.Mean(d), synth.SE(d))
	fmt.Fprintln(w, "Calibration of the highest-probability regions (true location inside)")
	for _, q := range []struct {
		name string
		hit  int
		fr   float64
	}{{"50% region", r.HPD50, r.HPD50Frac}, {"90% region", r.HPD90, r.HPD90F}} {
		lo, hi := analysis.Wilson(q.hit, r.InMap)
		fmt.Fprintf(w, "  %s  %3d/%-3d = %5.1f%%  (95%% CI %4.1f–%4.1f%%), covering %4.1f%% of the area\n",
			q.name, q.hit, r.InMap, 100*float64(q.hit)/float64(max(1, r.InMap)), 100*lo, 100*hi, 100*q.fr)
	}
	if r.HoldN > 0 {
		fmt.Fprintf(w, "  Temperature scaling fitted on the first half: tau = %.2f. On the held-out %d cases:\n", r.Tau, r.HoldN)
		fmt.Fprintf(w, "    raw map         50%% region %5.1f%%, 90%% region %5.1f%%\n", 100*r.HoldRaw50, 100*r.HoldRaw90)
		fmt.Fprintf(w, "    tempered map    50%% region %5.1f%%, 90%% region %5.1f%%\n", 100*r.HoldCal50, 100*r.HoldCal90)
	}
	fmt.Fprintln(w, "\nSearch outcome against the simulated person (same detection draws for every planner)")
	fmt.Fprintln(w, "  Planner                 predicted POS   found        95% CI")
	for k, name := range synth.Planners {
		lo, hi := analysis.Wilson(r.Found[k], r.N)
		fmt.Fprintf(w, "  %-22s  %6.1f%%        %3d/%-3d %5.1f%%  %4.1f–%4.1f%%\n", name, 100*r.PredPOS[k], r.Found[k], r.N,
			100*float64(r.Found[k])/float64(r.N), 100*lo, 100*hi)
	}
}
