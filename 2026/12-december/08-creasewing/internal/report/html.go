package report

import (
	"fmt"
	"html/template"
	"io"
	"math"
	"strings"

	"github.com/reihooneh/daily-challenges/creasewing/internal/flight"
	"github.com/reihooneh/daily-challenges/creasewing/internal/montecarlo"
)

// Input is everything the HTML report shows.
type Input struct {
	Model   *flight.Model
	Trim    *flight.Trim // nil if the plane has no stable glide
	Modes   []flight.Mode
	Batch   montecarlo.Summary
	Nominal flight.Flight
	Notes   []string
}

// svg helpers: every value written into SVG is a number we computed, never
// user text, so the markup cannot be injected through a design file.
type svg struct {
	sb   strings.Builder
	w, h float64
}

func newSVG(w, h float64, label string) *svg {
	s := &svg{w: w, h: h}
	fmt.Fprintf(&s.sb, `<svg viewBox="0 0 %g %g" role="img" aria-label="%s" preserveAspectRatio="xMidYMid meet">`, w, h, template.HTMLEscapeString(label))
	return s
}
func (s *svg) add(format string, a ...any) { fmt.Fprintf(&s.sb, format, a...) }
func (s *svg) done() template.HTML         { s.sb.WriteString("</svg>"); return template.HTML(s.sb.String()) } // #nosec: numeric content only

type axes struct {
	x0, x1, y0, y1        float64 // data range
	left, right, top, bot float64
	w, h                  float64
}

func (a axes) X(v float64) float64 { return a.left + (v-a.x0)/(a.x1-a.x0)*(a.w-a.left-a.right) }
func (a axes) Y(v float64) float64 { return a.h - a.bot - (v-a.y0)/(a.y1-a.y0)*(a.h-a.top-a.bot) }

func (s *svg) frame(a axes, xlabel, ylabel string, xt, yt []float64, fmtX, fmtY string) {
	for _, t := range xt {
		x := a.X(t)
		s.add(`<line class="grid" x1="%.1f" y1="%.1f" x2="%.1f" y2="%.1f"/>`, x, a.top, x, a.h-a.bot)
		s.add(`<text class="tick" x="%.1f" y="%.1f" text-anchor="middle">`+fmtX+`</text>`, x, a.h-a.bot+16, t)
	}
	for _, t := range yt {
		y := a.Y(t)
		s.add(`<line class="grid" x1="%.1f" y1="%.1f" x2="%.1f" y2="%.1f"/>`, a.left, y, a.w-a.right, y)
		s.add(`<text class="tick" x="%.1f" y="%.1f" text-anchor="end">`+fmtY+`</text>`, a.left-6, y+4, t)
	}
	s.add(`<line class="axis" x1="%.1f" y1="%.1f" x2="%.1f" y2="%.1f"/>`, a.left, a.h-a.bot, a.w-a.right, a.h-a.bot)
	s.add(`<text class="lab" x="%.1f" y="%.1f" text-anchor="middle">%s</text>`, (a.left+a.w-a.right)/2, a.h-4, xlabel)
	s.add(`<text class="lab" x="12" y="%.1f" text-anchor="middle" transform="rotate(-90 12 %.1f)">%s</text>`, (a.top+a.h-a.bot)/2, (a.top+a.h-a.bot)/2, ylabel)
}

func ticks(lo, hi float64, n int) []float64 {
	span := hi - lo
	if span <= 0 {
		return []float64{lo}
	}
	raw := span / float64(n)
	mag := math.Pow(10, math.Floor(math.Log10(raw)))
	step := mag
	for _, m := range []float64{1, 2, 5, 10} {
		if m*mag >= raw {
			step = m * mag
			break
		}
	}
	var t []float64
	for v := math.Ceil(lo/step) * step; v <= hi+1e-9; v += step {
		t = append(t, math.Round(v/step)*step)
	}
	return t
}

// planform: lattice panels shaded by their share of lift, with CG and NP.
func planform(m *flight.Model) template.HTML {
	r := m.Lattice
	minX, maxX, maxY := math.Inf(1), math.Inf(-1), 0.0
	for _, p := range r.Panels {
		for _, c := range p.Corners {
			minX, maxX = math.Min(minX, c.X), math.Max(maxX, c.X)
			maxY = math.Max(maxY, math.Abs(c.Y))
		}
	}
	W, H := 640.0, 360.0
	sc := math.Min((W-80)/(2*maxY), (H-60)/(maxX-minX))
	cx := W / 2
	py := func(x float64) float64 { return 30 + (x-minX)*sc }
	gmax := 0.0
	for i, p := range r.Panels {
		gmax = math.Max(gmax, math.Abs(r.Gamma[1][i])/p.Area)
	}
	s := newSVG(W, H, "Planform with vortex lattice")
	for i, p := range r.Panels {
		load := math.Abs(r.Gamma[1][i]) / p.Area / gmax
		pts := ""
		for _, c := range p.Corners {
			pts += fmt.Sprintf("%.1f,%.1f ", cx+c.Y*sc, py(c.X))
		}
		cls := "pan"
		if p.Elevator {
			cls = "pan elev"
		}
		s.add(`<polygon class="%s" points="%s" style="fill-opacity:%.2f"/>`, cls, pts, 0.12+0.8*math.Sqrt(load))
	}
	mark := func(x float64, cls, label string, dy float64) {
		y := py(x)
		s.add(`<line class="%s" x1="%.1f" y1="%.1f" x2="%.1f" y2="%.1f"/>`, cls, cx-maxY*sc-10, y, cx+maxY*sc+10, y)
		s.add(`<text class="tick %s-t" x="%.1f" y="%.1f">%s</text>`, cls, cx+maxY*sc+14, y+4+dy, label)
	}
	mark(m.XCG, "cg", fmt.Sprintf("CG %.0f mm", m.XCG*1e3), -6)
	mark(r.XNP, "np", fmt.Sprintf("NP %.0f mm", r.XNP*1e3), 10)
	s.add(`<text class="tick" x="%.1f" y="18" text-anchor="middle">nose ↑ · darker panels carry more lift · orange-edged rows are the elevator</text>`, cx)
	return s.done()
}

// spanLoad compares the main surface's lift distribution with the ellipse.
func spanLoad(m *flight.Model) template.HTML {
	r := m.Lattice
	half := r.Span / 2
	var ys, ls []float64
	tot := 0.0
	for _, st := range r.Strips {
		if st.Surface == 0 {
			ys = append(ys, st.Y/half)
			ls = append(ls, st.Gamma[1])
			tot += st.Gamma[1] * st.DY
		}
	}
	// Ellipse with the same total lift: Γ0 π b/4 = tot.
	g0 := tot / (math.Pi * half / 2)
	ymax := g0
	for _, l := range ls {
		ymax = math.Max(ymax, l)
	}
	a := axes{-1, 1, 0, ymax * 1.15, 50, 20, 16, 40, 640, 260}
	s := newSVG(a.w, a.h, "Spanwise lift distribution")
	s.frame(a, "position along the span (tip to tip)", "circulation", ticks(-1, 1, 4), ticks(0, ymax, 4), "%.1f", "%.2f")
	var el strings.Builder
	for i := 0; i <= 80; i++ {
		y := -1 + 2*float64(i)/80
		fmt.Fprintf(&el, "%.1f,%.1f ", a.X(y), a.Y(g0*math.Sqrt(math.Max(0, 1-y*y))))
	}
	s.add(`<polyline class="ref" points="%s"/>`, el.String())
	var pl strings.Builder
	order := sortIdx(ys)
	for _, i := range order {
		fmt.Fprintf(&pl, "%.1f,%.1f ", a.X(ys[i]), a.Y(ls[i]))
	}
	s.add(`<polyline class="s1" points="%s"/>`, pl.String())
	for _, i := range order {
		s.add(`<circle class="d1" cx="%.1f" cy="%.1f" r="2.5"/>`, a.X(ys[i]), a.Y(ls[i]))
	}
	return s.done()
}

// flightFan draws the batch's recorded trajectories side on.
func flightFan(in Input) template.HTML {
	fs := in.Batch.Flights
	maxX, maxH, minX := 1.0, 1.0, 0.0
	all := append([]flight.Flight{in.Nominal}, fs...)
	for _, f := range all {
		for _, p := range f.Path {
			maxX, maxH, minX = math.Max(maxX, p.X), math.Max(maxH, p.H), math.Min(minX, p.X)
		}
	}
	a := axes{minX, maxX * 1.05, 0, maxH * 1.1, 44, 16, 14, 40, 640, 280}
	s := newSVG(a.w, a.h, "Side view of simulated throws")
	s.frame(a, "distance (m)", "height (m)", ticks(minX, maxX, 6), ticks(0, maxH, 4), "%g", "%g")
	line := func(f flight.Flight, cls string) {
		var sb strings.Builder
		step := max(1, len(f.Path)/300)
		for i := 0; i < len(f.Path); i += step {
			p := f.Path[i]
			fmt.Fprintf(&sb, "%.1f,%.1f ", a.X(p.X), a.Y(p.H))
		}
		if n := len(f.Path); n > 0 {
			fmt.Fprintf(&sb, "%.1f,%.1f", a.X(f.Path[n-1].X), a.Y(f.Path[n-1].H))
		}
		s.add(`<polyline class="%s" points="%s"/>`, cls, sb.String())
	}
	for _, f := range fs {
		line(f, "fan")
	}
	line(in.Nominal, "s1 thick")
	return s.done()
}

// histogram of landing distances with the median and its bootstrap interval.
func distHist(b montecarlo.Summary) template.HTML {
	d := b.Distances
	if len(d) == 0 {
		return ""
	}
	lo, hi := d[0], d[len(d)-1]
	if hi-lo < 1e-6 {
		hi = lo + 1
	}
	bins := 24
	counts := make([]int, bins)
	for _, v := range d {
		k := int((v - lo) / (hi - lo) * float64(bins))
		if k == bins {
			k--
		}
		counts[k]++
	}
	most := 1
	for _, c := range counts {
		most = max(most, c)
	}
	a := axes{lo, hi, 0, float64(most) * 1.1, 44, 16, 14, 40, 640, 240}
	s := newSVG(a.w, a.h, "Distribution of landing distances")
	s.add(`<rect class="ci" x="%.1f" y="%.1f" width="%.1f" height="%.1f"/>`, a.X(b.MedianLo), a.top, math.Max(1, a.X(b.MedianHi)-a.X(b.MedianLo)), a.h-a.top-a.bot)
	s.frame(a, "landing distance (m)", "throws", ticks(lo, hi, 6), ticks(0, float64(most), 4), "%g", "%g")
	bw := (a.w - a.left - a.right) / float64(bins)
	for i, c := range counts {
		x := a.X(lo + (hi-lo)*float64(i)/float64(bins))
		s.add(`<rect class="bar" x="%.1f" y="%.1f" width="%.1f" height="%.1f" rx="2"/>`, x+1, a.Y(float64(c)), bw-2, a.Y(0)-a.Y(float64(c)))
	}
	s.add(`<line class="med" x1="%.1f" y1="%.1f" x2="%.1f" y2="%.1f"/>`, a.X(b.Median), a.top, a.X(b.Median), a.h-a.bot)
	return s.done()
}

// polar: lift-to-drag ratio and lift coefficient against angle of attack.
func polar(m *flight.Model, v float64) template.HTML {
	var as, ld, cl []float64
	for d := 0.0; d <= 45; d += 0.5 {
		a := d * math.Pi / 180
		c := m.Aero(a, 0, v)
		as, ld, cl = append(as, d), append(ld, c.CL/c.CD), append(cl, c.CL)
	}
	ymin, ymax := 0.0, 0.0
	for i := range ld {
		ymin, ymax = math.Min(ymin, math.Min(ld[i], cl[i])), math.Max(ymax, math.Max(ld[i], cl[i]))
	}
	a := axes{0, 45, ymin, ymax * 1.1, 44, 16, 14, 40, 640, 260}
	s := newSVG(a.w, a.h, "Lift and lift-to-drag ratio against angle of attack")
	s.frame(a, "angle of attack (°)", "CL and L/D", ticks(0, 45, 7), ticks(ymin, ymax, 5), "%g", "%g")
	pl := func(y []float64, cls string) {
		var sb strings.Builder
		for i := range as {
			fmt.Fprintf(&sb, "%.1f,%.1f ", a.X(as[i]), a.Y(y[i]))
		}
		s.add(`<polyline class="%s" points="%s"/>`, cls, sb.String())
	}
	pl(ld, "s1")
	pl(cl, "s2")
	s.add(`<line class="axis" x1="%.1f" y1="%.1f" x2="%.1f" y2="%.1f"/>`, a.left, a.Y(0), a.w-a.right, a.Y(0))
	return s.done()
}

// splane plots the eigenvalues of the linearised glide.
func splane(modes []flight.Mode) template.HTML {
	if len(modes) == 0 {
		return ""
	}
	re0, re1, im1 := -1.0, 1.0, 1.0
	for _, md := range modes {
		re0 = math.Min(re0, real(md.Lambda))
		re1 = math.Max(re1, real(md.Lambda))
		im1 = math.Max(im1, math.Abs(imag(md.Lambda)))
	}
	a := axes{re0 * 1.15, re1*1.15 + 1, -im1 * 1.2, im1 * 1.2, 44, 16, 14, 40, 640, 260}
	s := newSVG(a.w, a.h, "Eigenvalues of the linearised glide")
	s.add(`<rect class="unstable" x="%.1f" y="%.1f" width="%.1f" height="%.1f"/>`, a.X(0), a.top, a.w-a.right-a.X(0), a.h-a.top-a.bot)
	s.frame(a, "real part (1/s): left of zero decays", "imaginary (rad/s)", ticks(a.x0, a.x1, 6), ticks(a.y0, a.y1, 4), "%g", "%g")
	for _, md := range modes {
		for _, sg := range []float64{1, -1} {
			if sg < 0 && imag(md.Lambda) == 0 {
				continue
			}
			x, y := a.X(real(md.Lambda)), a.Y(sg*imag(md.Lambda))
			s.add(`<path class="root" d="M%.1f %.1fl8 8m0 -8l-8 8"/>`, x-4, y-4)
		}
		s.add(`<text class="tick" x="%.1f" y="%.1f" text-anchor="middle">%s</text>`, a.X(real(md.Lambda)), a.Y(imag(md.Lambda))-10, md.Name)
	}
	return s.done()
}

func sortIdx(v []float64) []int {
	idx := make([]int, len(v))
	for i := range idx {
		idx[i] = i
	}
	for i := 1; i < len(idx); i++ {
		for j := i; j > 0 && v[idx[j]] < v[idx[j-1]]; j-- {
			idx[j], idx[j-1] = idx[j-1], idx[j]
		}
	}
	return idx
}

// WriteHTML renders the report.
func WriteHTML(w io.Writer, in Input) error {
	m := in.Model
	v := 5.0
	if in.Trim != nil {
		v = in.Trim.V
	}
	data := map[string]any{
		"Name": m.Name, "In": in, "M": m, "R": m.Lattice,
		"Planform": planform(m), "Span": spanLoad(m), "Fan": flightFan(in),
		"Hist": distHist(in.Batch), "Polar": polar(m, v), "SPlane": splane(in.Modes),
		"Mass": fmt.Sprintf("%.2f g", m.Mass*1e3), "SM": fmt.Sprintf("%.1f%%", m.SM*100),
		"Median": fmt.Sprintf("%.2f m", in.Batch.Median),
		"CI":     fmt.Sprintf("%.2f–%.2f m", in.Batch.MedianLo, in.Batch.MedianHi),
		"P":      fmt.Sprintf("%.2f / %.2f m", in.Batch.P10, in.Batch.P90),
		"Stall":  fmt.Sprintf("%.0f%%", in.Batch.StallRate*100),
	}
	return page.Execute(w, data)
}

var page = template.Must(template.New("r").Funcs(template.FuncMap{
	"deg": func(r float64) string { return fmt.Sprintf("%.1f°", r*180/math.Pi) },
	"f2":  func(x float64) string { return fmt.Sprintf("%.3f", x) },
	"f1":  func(x float64) string { return fmt.Sprintf("%.2f", x) },
}).Parse(pageTmpl))
