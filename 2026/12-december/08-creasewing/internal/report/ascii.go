// Package report renders results: plain tables and a side-view flight
// plot for the terminal, and a self-contained HTML report with SVG charts.
package report

import (
	"fmt"
	"math"
	"strings"

	"github.com/reihooneh/daily-challenges/creasewing/internal/flight"
)

// SideView draws flights in a character grid, side on: distance across,
// height up. The first flight is drawn with '*', the rest with '.'.
func SideView(fs []flight.Flight, width, height int) string {
	if width < 20 || width > 200 || height < 5 || height > 80 || len(fs) == 0 {
		return ""
	}
	maxX, maxH, minX := 0.5, 0.5, 0.0
	for _, f := range fs {
		for _, p := range f.Path {
			maxX = math.Max(maxX, p.X)
			minX = math.Min(minX, p.X)
			maxH = math.Max(maxH, p.H)
		}
	}
	grid := make([][]rune, height)
	for i := range grid {
		grid[i] = []rune(strings.Repeat(" ", width))
	}
	plot := func(x, h float64, r rune) {
		c := int((x - minX) / (maxX - minX) * float64(width-1))
		row := height - 1 - int(h/maxH*float64(height-1))
		if c >= 0 && c < width && row >= 0 && row < height {
			if grid[row][c] != '*' {
				grid[row][c] = r
			}
		}
	}
	for i := len(fs) - 1; i >= 0; i-- {
		r := '.'
		if i == 0 {
			r = '*'
		}
		path := fs[i].Path
		for k := 1; k < len(path); k++ { // draw the segments, not just the steps
			a, b := path[k-1], path[k]
			n := 1 + int(math.Hypot(b.X-a.X, b.H-a.H)/(maxX-minX)*float64(width)*2)
			for j := 0; j <= n; j++ {
				t := float64(j) / float64(n)
				plot(a.X+t*(b.X-a.X), a.H+t*(b.H-a.H), r)
			}
		}
	}
	var sb strings.Builder
	for i, row := range grid {
		label := "      "
		if i == 0 {
			label = fmt.Sprintf("%4.1fm ", maxH)
		}
		sb.WriteString(label + "|" + string(row) + "\n")
	}
	sb.WriteString("   0m +" + strings.Repeat("-", width) + "\n")
	sb.WriteString(fmt.Sprintf("       %-*s%6.1f m\n", width-6, fmt.Sprintf("%.1f m", minX), maxX))
	return sb.String()
}

// Histogram draws a horizontal bar chart of values.
func Histogram(values []float64, bins, width int, unit string) string {
	if len(values) == 0 || bins < 2 || bins > 60 || width < 10 || width > 200 {
		return ""
	}
	lo, hi := values[0], values[0]
	for _, v := range values {
		lo, hi = math.Min(lo, v), math.Max(hi, v)
	}
	if hi-lo < 1e-9 {
		hi = lo + 1
	}
	counts := make([]int, bins)
	for _, v := range values {
		b := int((v - lo) / (hi - lo) * float64(bins))
		if b == bins {
			b--
		}
		counts[b]++
	}
	most := 1
	for _, c := range counts {
		most = max(most, c)
	}
	var sb strings.Builder
	for i, c := range counts {
		a := lo + (hi-lo)*float64(i)/float64(bins)
		bar := strings.Repeat("█", c*width/most)
		sb.WriteString(fmt.Sprintf("%6.2f %s | %-*s %d\n", a, unit, width, bar, c))
	}
	return sb.String()
}

// Table renders rows with aligned columns.
func Table(header []string, rows [][]string) string {
	w := make([]int, len(header))
	for i, h := range header {
		w[i] = len([]rune(h))
	}
	for _, r := range rows {
		for i := range r {
			if i < len(w) {
				w[i] = max(w[i], len([]rune(r[i])))
			}
		}
	}
	var sb strings.Builder
	line := func(cells []string) {
		for i, c := range cells {
			if i >= len(w) {
				break
			}
			pad := w[i] - len([]rune(c))
			if i == 0 {
				sb.WriteString(c + strings.Repeat(" ", pad))
			} else {
				sb.WriteString("  " + strings.Repeat(" ", pad) + c)
			}
		}
		sb.WriteString("\n")
	}
	line(header)
	sep := make([]string, len(header))
	for i := range sep {
		sep[i] = strings.Repeat("─", w[i])
	}
	line(sep)
	for _, r := range rows {
		line(r)
	}
	return sb.String()
}
