package report

import (
	"crypto/sha256"
	"encoding/base64"
	"fmt"
	"html"
	"io"
	"math"
	"strings"

	"github.com/reihooneh/daily-challenges/seekfold/internal/analysis"
	"github.com/reihooneh/daily-challenges/seekfold/internal/motion"
	"github.com/reihooneh/daily-challenges/seekfold/internal/scenario"
	"github.com/reihooneh/daily-challenges/seekfold/internal/search"
	"github.com/reihooneh/daily-challenges/seekfold/internal/terrain"
)

// Page holds everything the HTML report shows.
type Page struct {
	S        *scenario.Scenario
	G        *terrain.Grid
	M        *motion.Model
	Map      []float64 // the map whose regions are drawn (tempered)
	Tau      float64
	Row      float64
	Post     []float64
	Events   []motion.EventLog
	Spec     search.Spec
	Plan     *search.Result
	Baseline []*search.Result
	BaseName []string
	PosQ     []float64 // 5%, 50%, 95% of POS under sweep-width uncertainty
}

// The style is Risograph: two spot inks (fluorescent pink and medium blue)
// printed over each other on cream stock, with slight misregistration and
// grain. No web fonts, no scripts, no external requests.
const style = `
:root{--paper:#f4efe3;--pink:#ff48b0;--blue:#0078bf;--ink:#1d2a44}
*{box-sizing:border-box}
body{margin:0;background:var(--paper);color:var(--ink);font:16px/1.5 "Courier New",Courier,ui-monospace,monospace}
main{max-width:1060px;margin:0 auto;padding:clamp(14px,4vw,40px)}
h1{font:900 clamp(2.4rem,9vw,5.6rem)/0.9 Impact,"Arial Narrow","Helvetica Neue",sans-serif;letter-spacing:.02em;margin:.2em 0;color:var(--pink);text-shadow:3px 2px 0 var(--blue);mix-blend-mode:multiply;text-transform:uppercase;overflow-wrap:anywhere}
h2{font:800 clamp(1.3rem,4vw,2rem)/1.05 Impact,"Arial Narrow",sans-serif;text-transform:uppercase;color:var(--blue);border-bottom:3px dashed var(--pink);padding-bottom:.2em;margin:1.8em 0 .6em}
.kicker{font-weight:700;letter-spacing:.2em;text-transform:uppercase;color:var(--blue)}
.lede{max-width:62ch}
.stats{display:grid;grid-template-columns:repeat(auto-fit,minmax(170px,1fr));gap:14px;margin:1.4em 0}
.stat{border:3px solid var(--blue);padding:12px;background:rgba(255,72,176,.12);transform:rotate(-.4deg)}
.stat:nth-child(2n){transform:rotate(.5deg);border-color:var(--pink);background:rgba(0,120,191,.10)}
.stat b{display:block;font:900 2rem/1 Impact,"Arial Narrow",sans-serif;color:var(--pink);mix-blend-mode:multiply}
.stat:nth-child(2n) b{color:var(--blue)}
figure{margin:0}
.map{width:100%;height:auto;display:block;background:#fffaf0;border:3px solid var(--ink)}
figcaption{font-size:.85rem;margin-top:.4em}
.wrap{overflow-x:auto;-webkit-overflow-scrolling:touch}
table{border-collapse:collapse;width:100%;min-width:520px;font-size:.92rem}
th,td{padding:6px 8px;text-align:left;border-bottom:2px dotted var(--blue);vertical-align:top}
th{color:var(--pink);text-transform:uppercase;letter-spacing:.08em;font-size:.8rem}
td.n{text-align:right;font-variant-numeric:tabular-nums;white-space:nowrap}
.two table{min-width:0}
.two section{min-width:0}
.bar{height:12px;background:var(--pink);mix-blend-mode:multiply;min-width:1px}
.bar.b{background:var(--blue)}
.two{display:grid;grid-template-columns:repeat(auto-fit,minmax(min(100%,420px),1fr));gap:24px}
.legend{display:flex;flex-wrap:wrap;gap:10px 18px;font-size:.85rem;margin-top:.6em}
.legend span{display:inline-flex;align-items:center;gap:6px}
.sw{width:16px;height:16px;display:inline-block;border:1px solid var(--ink)}
.note{border-left:6px solid var(--pink);padding:.4em 1em;background:rgba(0,120,191,.07);max-width:70ch}
footer{margin-top:3em;font-size:.8rem;opacity:.8}
`

var bandOpacity = []float64{1, 0.8, 0.6, 0.42, 0.26, 0.12}

// CSP returns the Content-Security-Policy for the report: nothing loads,
// nothing runs, and only the one inline style block (by hash) applies.
func CSP() string {
	sum := sha256.Sum256([]byte(style))
	return "default-src 'none'; style-src 'sha256-" + base64.StdEncoding.EncodeToString(sum[:]) + "'; img-src 'none'; base-uri 'none'; form-action 'none'"
}

func pct(x float64) string { return fmt.Sprintf("%.1f%%", 100*x) }

// WriteHTML writes the report.
func WriteHTML(w io.Writer, pg *Page) error {
	var b strings.Builder
	esc := html.EscapeString
	name := pg.S.Name
	if name == "" {
		name = "Search area"
	}
	b.WriteString("<!DOCTYPE html>\n<html lang=\"en\"><head><meta charset=\"utf-8\">")
	b.WriteString("<meta name=\"viewport\" content=\"width=device-width,initial-scale=1\">")
	fmt.Fprintf(&b, "<meta http-equiv=\"Content-Security-Policy\" content=\"%s\">", CSP())
	fmt.Fprintf(&b, "<title>Seekfold · %s</title><style>%s</style></head><body><main>", esc(name), style)
	fmt.Fprintf(&b, "<p class=\"kicker\">Seekfold search plan · %.2f h since last seen</p><h1>%s</h1>", pg.S.HoursSinceLastSeen, esc(name))
	b.WriteString("<p class=\"lede\">Where the missing person is likely to be now, given the terrain, how people in their situation move, and every search and clue so far; and how to spend the next periods' searcher-hours to find them soonest.</p>")

	_, n50 := analysis.HPD(pg.Map, 0.5)
	cellKm2 := pg.G.Cell * pg.G.Cell / 1e6
	final := pg.Plan.CumPOS[len(pg.Plan.CumPOS)-1]
	b.WriteString("<div class=\"stats\">")
	fmt.Fprintf(&b, "<div class=\"stat\"><b>%s</b>chance of finding them with this plan</div>", pct(final))
	if len(pg.PosQ) == 3 {
		fmt.Fprintf(&b, "<div class=\"stat\"><b>%s–%s</b>90%% range if sweep widths are off</div>", pct(pg.PosQ[0]), pct(pg.PosQ[2]))
	}
	fmt.Fprintf(&b, "<div class=\"stat\"><b>%.2f km²</b>holds half the probability</div>", float64(n50)*cellKm2)
	fmt.Fprintf(&b, "<div class=\"stat\"><b>%s</b>chance they have left the map</div>", pct(pg.Row))
	b.WriteString("</div>")

	b.WriteString("<h2>Where they may be now</h2><figure>")
	b.WriteString(mapSVG(pg))
	fmt.Fprintf(&b, "<figcaption>Pink ink shows the highest-probability regions (darkest: the smallest area holding 10%% of the probability; palest: 99%%; drawn from the map tempered with tau = %.2f to correct the model's overconfidence). Blue ink shows tracks, water, segment boundaries and labels. The cross is the last-seen point; stars are clues.</figcaption>", pg.Tau)
	b.WriteString("<div class=\"legend\">")
	for k, bd := range Bands {
		fmt.Fprintf(&b, "<span>%s%.0f%% region</span>", swatch(bandOpacity[k]), 100*bd.Frac)
	}
	b.WriteString("</div></figure>")

	b.WriteString("<h2>The plan</h2><div class=\"wrap\"><table><tr><th>Period</th><th>Hours since seen</th><th>Searcher-hours by segment</th><th>Found by end</th><th></th></tr>")
	for t := 0; t < pg.Spec.Periods; t++ {
		var parts []string
		for s, e := range pg.Plan.Effort[t] {
			if e > 0.05 {
				parts = append(parts, fmt.Sprintf("%s&nbsp;%.1f", esc(pg.G.SegNames[s]), e))
			}
		}
		pos := pg.Plan.CumPOS[t]
		fmt.Fprintf(&b, "<tr><td>%d</td><td>%.2f–%.2f</td><td>%s</td><td class=\"n\">%s</td><td>%s</td></tr>",
			t+1, pg.S.HoursSinceLastSeen+float64(t)*pg.Spec.PeriodHours, pg.S.HoursSinceLastSeen+float64(t+1)*pg.Spec.PeriodHours,
			strings.Join(parts, " · "), pct(pos), bar(pos))
	}
	b.WriteString("</table></div>")
	b.WriteString(timelineSVG(pg))

	b.WriteString("<div class=\"two\"><section><h2>Against simpler plans</h2><div class=\"wrap\"><table><tr><th>Planner</th><th>Found by end</th></tr>")
	fmt.Fprintf(&b, "<tr><td>Seekfold (FAB, moving target)</td><td class=\"n\">%s</td></tr>", pct(final))
	for k, r := range pg.Baseline {
		fmt.Fprintf(&b, "<tr><td>%s</td><td class=\"n\">%s</td></tr>", esc(pg.BaseName[k]), pct(r.CumPOS[len(r.CumPOS)-1]))
	}
	b.WriteString("</table></div></section><section><h2>Who are we looking for?</h2><div class=\"wrap\"><table><tr><th>Strategy</th><th>km/h</th><th>Prior</th><th>Now</th></tr>")
	for k, h := range pg.M.Hyps {
		fmt.Fprintf(&b, "<tr><td>%s</td><td class=\"n\">%.2f</td><td class=\"n\">%s</td><td class=\"n\">%s</td></tr>", esc(h.Strategy), h.Speed, pct(h.Prior), pct(pg.Post[k]))
	}
	b.WriteString("</table></div></section></div>")

	b.WriteString("<h2>What the record says</h2>")
	if len(pg.Events) == 0 {
		b.WriteString("<p>No searches or clues recorded yet.</p>")
	} else {
		b.WriteString("<div class=\"wrap\"><table><tr><th>Hour</th><th>Event</th><th>Likelihood</th></tr>")
		for _, e := range pg.Events {
			fmt.Fprintf(&b, "<tr><td>%.2f</td><td>%s</td><td class=\"n\">%.3f</td></tr>", e.Hour, esc(e.Label), e.Evidence)
		}
		b.WriteString("</table></div>")
	}
	b.WriteString("<p class=\"note\">A planning aid, not a replacement for a trained search manager. The movement model, sweep widths and stopping times are assumptions to be replaced with local data (for example ISRID statistics for the subject's category and sweep-width trials in the local vegetation).</p>")
	b.WriteString("<footer>Made by Seekfold. No scripts, fonts or images are loaded; everything on this page is drawn in place.</footer></main></body></html>\n")
	_, err := io.WriteString(w, b.String())
	return err
}

// bar and swatch are small SVGs: a strict CSP blocks style attributes,
// but SVG presentation attributes are allowed.
func bar(f float64) string {
	return fmt.Sprintf("<svg viewBox=\"0 0 100 12\" width=\"120\" height=\"12\" aria-hidden=\"true\"><rect width=\"100\" height=\"12\" fill=\"none\" stroke=\"#0078bf\"/><rect width=\"%.1f\" height=\"12\" fill=\"#ff48b0\"/></svg>", 100*f)
}

func swatch(op float64) string {
	return fmt.Sprintf("<svg width=\"16\" height=\"16\" aria-hidden=\"true\"><rect width=\"16\" height=\"16\" fill=\"#ff48b0\" fill-opacity=\"%.2f\" stroke=\"#1d2a44\"/></svg>", op)
}

func mapSVG(pg *Page) string {
	g := pg.G
	const c = 10
	var b strings.Builder
	fmt.Fprintf(&b, "<svg class=\"map\" viewBox=\"-2 -2 %d %d\" role=\"img\" aria-label=\"Probability map of the search area\">", g.W*c+4, g.H*c+4)
	b.WriteString("<defs><filter id=\"grain\"><feTurbulence type=\"fractalNoise\" baseFrequency=\"0.9\" numOctaves=\"2\" seed=\"7\"/><feColorMatrix values=\"0 0 0 0 0.11 0 0 0 0 0.16 0 0 0 0 0.27 0 0 0 0.10 0\"/></filter>")
	b.WriteString("<pattern id=\"cliff\" width=\"4\" height=\"4\" patternUnits=\"userSpaceOnUse\"><path d=\"M0 4L4 0\" stroke=\"#1d2a44\" stroke-width=\"1\"/></pattern></defs>")
	band := BandOf(pg.Map)
	// Blue plate: water, tracks, cliffs (offset by half a unit for misregistration).
	b.WriteString("<g transform=\"translate(0.6 0.4)\">")
	for i := 0; i < g.W*g.H; i++ {
		x, y := i%g.W*c, i/g.W*c
		switch g.Cover[i] {
		case scenario.Water:
			fmt.Fprintf(&b, "<rect x=\"%d\" y=\"%d\" width=\"%d\" height=\"%d\" fill=\"#0078bf\" fill-opacity=\"0.75\"/>", x, y, c, c)
		case scenario.Track:
			fmt.Fprintf(&b, "<rect x=\"%d\" y=\"%d\" width=\"%d\" height=\"%d\" fill=\"#0078bf\" fill-opacity=\"0.28\"/>", x, y, c, c)
		case scenario.Forest:
			fmt.Fprintf(&b, "<circle cx=\"%d\" cy=\"%d\" r=\"1.3\" fill=\"#0078bf\" fill-opacity=\"0.35\"/>", x+5, y+5)
		case scenario.Cliff:
			fmt.Fprintf(&b, "<rect x=\"%d\" y=\"%d\" width=\"%d\" height=\"%d\" fill=\"url(#cliff)\"/>", x, y, c, c)
		}
	}
	b.WriteString("</g><g>")
	// Pink plate: probability bands.
	for i, k := range band {
		if k < 0 {
			continue
		}
		fmt.Fprintf(&b, "<rect x=\"%d\" y=\"%d\" width=\"%d\" height=\"%d\" fill=\"#ff48b0\" fill-opacity=\"%.2f\"/>", i%g.W*c, i/g.W*c, c, c, bandOpacity[k]*0.85)
	}
	b.WriteString("</g>")
	// Segment boundaries.
	b.WriteString("<path fill=\"none\" stroke=\"#0078bf\" stroke-width=\"1.2\" stroke-dasharray=\"3 2\" d=\"")
	for y := 0; y < g.H; y++ {
		for x := 0; x < g.W; x++ {
			i := y*g.W + x
			if x+1 < g.W && g.Seg[i] != g.Seg[i+1] {
				fmt.Fprintf(&b, "M%d %dv%d", (x+1)*c, y*c, c)
			}
			if y+1 < g.H && g.Seg[i] != g.Seg[i+g.W] {
				fmt.Fprintf(&b, "M%d %dh%d", x*c, (y+1)*c, c)
			}
		}
	}
	b.WriteString("\"/>")
	for s, cells := range g.SegCells {
		if len(cells) == 0 {
			continue
		}
		sx, sy := 0.0, 0.0
		for _, i := range cells {
			sx += float64(i%g.W) + 0.5
			sy += float64(i/g.W) + 0.5
		}
		sx, sy = sx/float64(len(cells))*c, sy/float64(len(cells))*c
		fmt.Fprintf(&b, "<text x=\"%.1f\" y=\"%.1f\" font-size=\"14\" font-family=\"Impact,Arial Narrow,sans-serif\" fill=\"#0078bf\" fill-opacity=\"0.8\" text-anchor=\"middle\" dominant-baseline=\"middle\">%s</text>", sx, sy, html.EscapeString(g.SegNames[s]))
	}
	ix, iy := pg.M.IPP%g.W*c+c/2, pg.M.IPP/g.W*c+c/2
	fmt.Fprintf(&b, "<path d=\"M%d %dl14 14M%d %dl-14 14\" stroke=\"#1d2a44\" stroke-width=\"3\"/>", ix-7, iy-7, ix+7, iy-7)
	for _, cl := range pg.S.Clues {
		cx, cy := float64(cl.X*c+c/2), float64(cl.Y*c+c/2)
		var pts []string
		for k := 0; k < 10; k++ {
			r := 9.0
			if k%2 == 1 {
				r = 4
			}
			a := float64(k)*math.Pi/5 - math.Pi/2
			pts = append(pts, fmt.Sprintf("%.1f,%.1f", cx+r*math.Cos(a), cy+r*math.Sin(a)))
		}
		fmt.Fprintf(&b, "<polygon points=\"%s\" fill=\"#ffe14d\" stroke=\"#1d2a44\" stroke-width=\"1.5\"><title>%s</title></polygon>", strings.Join(pts, " "), html.EscapeString(cl.Note))
	}
	fmt.Fprintf(&b, "<rect x=\"-2\" y=\"-2\" width=\"%d\" height=\"%d\" filter=\"url(#grain)\"/>", g.W*c+4, g.H*c+4)
	b.WriteString("</svg>")
	return b.String()
}

func timelineSVG(pg *Page) string {
	P := pg.Spec.Periods
	const w, h = 600.0, 160.0
	var b strings.Builder
	fmt.Fprintf(&b, "<figure><svg class=\"map\" viewBox=\"0 0 %.0f %.0f\" role=\"img\" aria-label=\"Cumulative chance of finding the person by period\">", w, h)
	fmt.Fprintf(&b, "<path d=\"M40 20V130H%.0f\" fill=\"none\" stroke=\"#1d2a44\" stroke-width=\"2\"/>", w-10)
	bw := (w - 60) / float64(P)
	prev := 0.0
	for t := 0; t < P; t++ {
		pos := pg.Plan.CumPOS[t]
		x := 45 + float64(t)*bw
		fmt.Fprintf(&b, "<rect x=\"%.1f\" y=\"%.1f\" width=\"%.1f\" height=\"%.1f\" fill=\"#0078bf\" fill-opacity=\"0.55\"/>", x, 130-110*prev, bw-6, 110*prev)
		fmt.Fprintf(&b, "<rect x=\"%.1f\" y=\"%.1f\" width=\"%.1f\" height=\"%.1f\" fill=\"#ff48b0\" fill-opacity=\"0.9\"/>", x+1.5, 130-110*pos, bw-6, 110*(pos-prev))
		fmt.Fprintf(&b, "<text x=\"%.1f\" y=\"146\" font-size=\"11\" text-anchor=\"middle\" fill=\"#1d2a44\">P%d</text>", x+(bw-6)/2, t+1)
		fmt.Fprintf(&b, "<text x=\"%.1f\" y=\"%.1f\" font-size=\"11\" text-anchor=\"middle\" fill=\"#1d2a44\">%.0f%%</text>", x+(bw-6)/2, 126-110*pos, 100*pos)
		prev = pos
	}
	b.WriteString("<text x=\"34\" y=\"24\" font-size=\"11\" text-anchor=\"end\" fill=\"#1d2a44\">100%</text><text x=\"34\" y=\"132\" font-size=\"11\" text-anchor=\"end\" fill=\"#1d2a44\">0</text>")
	b.WriteString("</svg><figcaption>Chance the person has been found by the end of each period: blue is what earlier periods already achieved, pink is what this period adds.</figcaption></figure>")
	return b.String()
}
