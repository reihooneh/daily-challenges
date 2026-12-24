// Command seekfold plans land search and rescue for a missing person.
package main

import (
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"math"
	"math/rand/v2"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/reihooneh/daily-challenges/seekfold/internal/analysis"
	"github.com/reihooneh/daily-challenges/seekfold/internal/motion"
	"github.com/reihooneh/daily-challenges/seekfold/internal/report"
	"github.com/reihooneh/daily-challenges/seekfold/internal/scenario"
	"github.com/reihooneh/daily-challenges/seekfold/internal/search"
	"github.com/reihooneh/daily-challenges/seekfold/internal/synth"
	"github.com/reihooneh/daily-challenges/seekfold/internal/terrain"
)

const usage = `seekfold - plan a land search for a missing person

  seekfold check   FILE              validate a scenario and summarise it
  seekfold map     FILE [-segments]  probability map now, as a text map
  seekfold update  FILE              what the searches and clues so far say
  seekfold plan    FILE [-samples N] [-sigma S] [-timeout D]
                                     optimal effort for the next periods
  seekfold score   FILE -x X -y Y    MapScore of the map for a find location
  seekfold report  FILE -o OUT.html  self-contained HTML report
  seekfold example [-seed N]         print a synthetic scenario (JSON)
  seekfold study   [-n N] [-seed N]  validation on synthetic searches
  seekfold bench                     timings
`

func main() {
	if err := run(os.Args[1:], os.Stdout); err != nil {
		fmt.Fprintln(os.Stderr, "seekfold:", err)
		os.Exit(1)
	}
}

func run(args []string, out io.Writer) error {
	if len(args) == 0 {
		fmt.Fprint(out, usage)
		return nil
	}
	cmd, rest := args[0], args[1:]
	switch cmd {
	case "check":
		return cmdCheck(rest, out)
	case "map":
		return cmdMap(rest, out)
	case "update":
		return cmdUpdate(rest, out)
	case "plan":
		return cmdPlan(rest, out)
	case "score":
		return cmdScore(rest, out)
	case "report":
		return cmdReport(rest, out)
	case "example":
		return cmdExample(rest, out)
	case "study":
		return cmdStudy(rest, out)
	case "bench":
		return cmdBench(rest, out)
	case "help", "-h", "--help":
		fmt.Fprint(out, usage)
		return nil
	}
	return fmt.Errorf("unknown command %q\n%s", cmd, usage)
}

// parse splits a FILE argument from flags in any order.
func parse(fs *flag.FlagSet, args []string) (string, error) {
	fs.SetOutput(io.Discard)
	var file string
	for len(args) > 0 {
		if err := fs.Parse(args); err != nil {
			return "", err
		}
		args = fs.Args()
		if len(args) > 0 {
			if file != "" {
				return "", errors.New("more than one file given")
			}
			file, args = args[0], args[1:]
		}
	}
	return file, nil
}

type prepared struct {
	s     *scenario.Scenario
	g     *terrain.Grid
	m     *motion.Model
	st    *motion.State
	log   []motion.EventLog
	rates []float64
	spec  search.Spec
}

func prepare(file string) (*prepared, error) {
	if file == "" {
		return nil, errors.New("no scenario file given")
	}
	s, err := scenario.Load(file)
	if err != nil {
		return nil, err
	}
	g := terrain.FromScenario(s)
	m := motion.New(s, g)
	rates := g.SegmentRates(s.Plan.SweepWidth, s.Plan.SearcherSpeedKmh)
	st, log := m.Replay(s, rates)
	if st.Normalize() <= 0 {
		return nil, errors.New("the record is impossible under every hypothesis (all probability removed)")
	}
	spec := search.Spec{Periods: s.Plan.Periods, PeriodHours: s.Plan.PeriodHours, Budget: s.Plan.Effort,
		Rate: rates, Cap: s.Plan.SegmentCap}
	return &prepared{s, g, m, st, log, rates, spec}, nil
}

func cmdCheck(args []string, out io.Writer) error {
	fs := flag.NewFlagSet("check", flag.ContinueOnError)
	file, err := parse(fs, args)
	if err != nil {
		return err
	}
	if file == "" {
		return errors.New("no scenario file given")
	}
	s, err := scenario.Load(file)
	if err != nil {
		return err
	}
	g := terrain.FromScenario(s)
	tt := g.TravelHours(s.IPP.Y*g.W + s.IPP.X)
	pass, reach := 0, 0
	for i := range g.Pass {
		if g.Pass[i] {
			pass++
			if !math.IsInf(tt[i], 1) {
				reach++
			}
		}
	}
	fmt.Fprintf(out, "OK: %q\n", s.Name)
	fmt.Fprintf(out, "Grid %d × %d cells of %.0f m (%.2f km²); passable %d, reachable on foot from the last-seen point %d\n",
		g.W, g.H, g.Cell, float64(g.W*g.H)*g.Cell*g.Cell/1e6, pass, reach)
	fmt.Fprintf(out, "Segments %d, hypotheses %d, searches %d, clues %d, planning %d × %.2f h\n",
		len(g.SegNames), s.Hypotheses(), len(s.Searches), len(s.Clues), s.Plan.Periods, s.Plan.PeriodHours)
	rates := g.SegmentRates(s.Plan.SweepWidth, s.Plan.SearcherSpeedKmh)
	for k, r := range rates {
		if r == 0 {
			fmt.Fprintf(out, "warning: segment %s has no searchable ground or zero sweep width\n", g.SegNames[k])
		}
	}
	if reach < pass {
		fmt.Fprintf(out, "warning: %d passable cells cannot be walked to from the last-seen point\n", pass-reach)
	}
	return nil
}

func cmdMap(args []string, out io.Writer) error {
	fs := flag.NewFlagSet("map", flag.ContinueOnError)
	segs := fs.Bool("segments", false, "also print the segment letters")
	tau := tauFlag(fs)
	file, err := parse(fs, args)
	if err != nil {
		return err
	}
	if err := checkTau(*tau); err != nil {
		return err
	}
	p, err := prepare(file)
	if err != nil {
		return err
	}
	mp, row := p.st.Map()
	fmt.Fprintf(out, "%s — %.2f h since last seen\n\n", p.s.Name, p.s.HoursSinceLastSeen)
	shown := analysis.Temper(mp, *tau)
	report.TextMap(out, p.g, shown, p.m.IPP, p.s.Clues)
	fmt.Fprintf(out, "     (regions drawn from the map tempered with tau = %.2f; see the README's calibration study)\n\n", *tau)
	report.Summary(out, p.g, shown, row)
	fmt.Fprintln(out)
	report.SegmentTable(out, p.g, mp, p.rates, 12)
	if *segs {
		fmt.Fprintln(out, "\nSegments")
		report.SegmentMap(out, p.s)
	}
	return nil
}

func cmdUpdate(args []string, out io.Writer) error {
	fs := flag.NewFlagSet("update", flag.ContinueOnError)
	file, err := parse(fs, args)
	if err != nil {
		return err
	}
	p, err := prepare(file)
	if err != nil {
		return err
	}
	report.Events(out, p.log)
	fmt.Fprintln(out)
	report.Hypotheses(out, p.m, p.st.Posterior(), nil)
	// What the person would look like without the record, for contrast.
	prior := p.m.NewState(p.s.IPP.Sigma)
	p.m.Advance(prior, p.s.HoursSinceLastSeen)
	mp0, _ := prior.Map()
	mp, _ := p.st.Map()
	poa0, poa := analysis.SegmentPOA(p.g, mp0), analysis.SegmentPOA(p.g, mp)
	fmt.Fprintln(out, "\nProbability of area before and after the record (largest changes)")
	type ch struct {
		k    int
		d    float64
		a, b float64
	}
	var cs []ch
	for k := range poa {
		cs = append(cs, ch{k, poa[k] - poa0[k], poa0[k], poa[k]})
	}
	for i := 1; i < len(cs); i++ {
		for j := i; j > 0 && math.Abs(cs[j].d) > math.Abs(cs[j-1].d); j-- {
			cs[j], cs[j-1] = cs[j-1], cs[j]
		}
	}
	for i, c := range cs {
		if i == 8 {
			break
		}
		fmt.Fprintf(out, "  %-4s %5.1f%% -> %5.1f%%  (%+.1f points)\n", p.g.SegNames[c.k], 100*c.a, 100*c.b, 100*c.d)
	}
	return nil
}

func plans(p *prepared, timeout time.Duration) (*search.Result, []*search.Result, error) {
	spec := p.spec
	if timeout > 0 {
		spec.Deadline = time.Now().Add(timeout)
	}
	fab, err := search.FAB(p.m, p.st, spec)
	if err != nil {
		return nil, nil, err
	}
	base := []*search.Result{search.Myopic(p.m, p.st, p.spec), search.Static(p.m, p.st, p.spec), search.Uniform(p.m, p.st, p.spec)}
	return fab, base, nil
}

func cmdPlan(args []string, out io.Writer) error {
	fs := flag.NewFlagSet("plan", flag.ContinueOnError)
	samples := fs.Int("samples", 40, "Monte Carlo samples for sweep-width uncertainty (0-500)")
	sigma := fs.Float64("sigma", 0.35, "log standard deviation of the sweep-width error (0-1.5)")
	timeout := fs.Duration("timeout", 60*time.Second, "time limit for the optimiser")
	file, err := parse(fs, args)
	if err != nil {
		return err
	}
	if *samples < 0 || *samples > 500 || !(*sigma >= 0 && *sigma <= 1.5) || *timeout <= 0 || *timeout > 30*time.Minute {
		return errors.New("flags out of range")
	}
	p, err := prepare(file)
	if err != nil {
		return err
	}
	fab, base, err := plans(p, *timeout)
	if err != nil {
		return err
	}
	fmt.Fprintf(out, "%s — plan from %.2f h after last seen (FAB converged in %d sweeps)\n\n", p.s.Name, p.s.HoursSinceLastSeen, fab.Iterations)
	report.Timeline(out, p.g, p.s.HoursSinceLastSeen, p.spec, fab)
	fmt.Fprintln(out)
	report.Compare(out, append([]string{"FAB (Seekfold)"}, synth.Planners[1:]...), append([]*search.Result{fab}, base...))
	if *samples > 0 {
		xs := analysis.SweepUncertainty(p.m, p.st, p.spec, fab.Effort, *samples, *sigma, 1)
		q := analysis.Quantiles(xs, 0.05, 0.5, 0.95)
		fmt.Fprintf(out, "\nIf sweep widths are off by a log-normal factor (σ = %.2f, %d samples): POS %.1f%% (5%%) · %.1f%% (median) · %.1f%% (95%%)\n",
			*sigma, *samples, 100*q[0], 100*q[1], 100*q[2])
	}
	fmt.Fprintln(out)
	report.Hypotheses(out, p.m, p.st.Posterior(), fab.HypMiss)
	return nil
}

func cmdScore(args []string, out io.Writer) error {
	fs := flag.NewFlagSet("score", flag.ContinueOnError)
	x := fs.Int("x", -1, "find column")
	y := fs.Int("y", -1, "find row")
	tau := tauFlag(fs)
	file, err := parse(fs, args)
	if err != nil {
		return err
	}
	if err := checkTau(*tau); err != nil {
		return err
	}
	p, err := prepare(file)
	if err != nil {
		return err
	}
	if *x < 0 || *y < 0 || *x >= p.g.W || *y >= p.g.H || !p.g.Pass[*y*p.g.W+*x] {
		return errors.New("find location must be a passable cell on the map")
	}
	mp, _ := p.st.Map()
	f := *y*p.g.W + *x
	ring := analysis.RingMap(p.g, mp, p.m.IPP, 2)
	fmt.Fprintf(out, "MapScore of the Seekfold map: %.3f\n", analysis.MapScore(mp, p.g.Pass, f))
	fmt.Fprintf(out, "MapScore of a distance-ring map with the same distances: %.3f\n", analysis.MapScore(ring, p.g.Pass, f))
	for _, fr := range []float64{0.25, 0.5, 0.9} {
		mask, _ := analysis.HPD(analysis.Temper(mp, *tau), fr)
		fmt.Fprintf(out, "Inside the %2.0f%% region: %v\n", 100*fr, mask[f])
	}
	return nil
}

// safeOutput opens an .html file for writing, refusing anything that is not
// a regular file or a new file in an existing directory.
func safeOutput(path string) (*os.File, error) {
	if path == "" || strings.ContainsRune(path, 0) {
		return nil, errors.New("no output path")
	}
	if strings.ToLower(filepath.Ext(path)) != ".html" {
		return nil, errors.New("output must end in .html")
	}
	if fi, err := os.Lstat(path); err == nil {
		if !fi.Mode().IsRegular() {
			return nil, errors.New("output exists and is not a regular file")
		}
	} else if !errors.Is(err, os.ErrNotExist) {
		return nil, err
	}
	if fi, err := os.Stat(filepath.Dir(path)); err != nil || !fi.IsDir() {
		return nil, errors.New("output directory does not exist")
	}
	return os.OpenFile(path, os.O_WRONLY|os.O_CREATE|os.O_TRUNC, 0o644)
}

func cmdReport(args []string, out io.Writer) error {
	fs := flag.NewFlagSet("report", flag.ContinueOnError)
	o := fs.String("o", "", "output .html file")
	tau := tauFlag(fs)
	file, err := parse(fs, args)
	if err != nil {
		return err
	}
	if err := checkTau(*tau); err != nil {
		return err
	}
	p, err := prepare(file)
	if err != nil {
		return err
	}
	f, err := safeOutput(*o)
	if err != nil {
		return err
	}
	defer f.Close()
	fab, base, err := plans(p, 60*time.Second)
	if err != nil {
		return err
	}
	mp, row := p.st.Map()
	q := analysis.Quantiles(analysis.SweepUncertainty(p.m, p.st, p.spec, fab.Effort, 40, 0.35, 1), 0.05, 0.5, 0.95)
	pg := &report.Page{S: p.s, G: p.g, M: p.m, Map: analysis.Temper(mp, *tau), Tau: *tau, Row: row, Post: p.st.Posterior(), Events: p.log,
		Spec: p.spec, Plan: fab, Baseline: base, BaseName: synth.Planners[1:], PosQ: q}
	if err := report.WriteHTML(f, pg); err != nil {
		return err
	}
	fmt.Fprintf(out, "wrote %s\n", *o)
	return f.Close()
}

func cmdExample(args []string, out io.Writer) error {
	fs := flag.NewFlagSet("example", flag.ContinueOnError)
	seed := fs.Uint64("seed", 7, "random seed")
	if _, err := parse(fs, args); err != nil {
		return err
	}
	s := synth.Scenario(rand.New(rand.NewPCG(*seed, 1)), synth.Defaults())
	s.Name = fmt.Sprintf("Synthetic search area %d", *seed)
	enc := json.NewEncoder(out)
	enc.SetIndent("", " ")
	return enc.Encode(s)
}

func cmdStudy(args []string, out io.Writer) error {
	fs := flag.NewFlagSet("study", flag.ContinueOnError)
	n := fs.Int("n", 60, "number of synthetic searches (1-1000)")
	seed := fs.Uint64("seed", 2026, "random seed")
	if _, err := parse(fs, args); err != nil {
		return err
	}
	if *n < 1 || *n > 1000 {
		return errors.New("-n must be 1..1000")
	}
	t0 := time.Now()
	r := synth.Study(*n, *seed, synth.Defaults())
	report.Study(out, r)
	fmt.Fprintf(out, "\n(%d searches in %.1f s)\n", *n, time.Since(t0).Seconds())
	return nil
}

func cmdBench(args []string, out io.Writer) error {
	fs := flag.NewFlagSet("bench", flag.ContinueOnError)
	if _, err := parse(fs, args); err != nil {
		return err
	}
	fmt.Fprintln(out, "Grid      hyps  replay 4 h   FAB plan (4 × 2 h)   sweeps   per sweep")
	for _, side := range []int{32, 48, 64, 96} {
		o := synth.Defaults()
		o.Side = side
		s := synth.Scenario(rand.New(rand.NewPCG(3, 3)), o)
		g := terrain.FromScenario(s)
		m := motion.New(s, g)
		rates := g.SegmentRates(s.Plan.SweepWidth, s.Plan.SearcherSpeedKmh)
		t0 := time.Now()
		st, _ := m.Replay(s, rates)
		st.Normalize()
		tr := time.Since(t0)
		spec := search.Spec{Periods: 4, PeriodHours: 2, Budget: s.Plan.Effort, Rate: rates}
		t1 := time.Now()
		r, err := search.FAB(m, st, spec)
		if err != nil {
			return err
		}
		tf := time.Since(t1)
		fmt.Fprintf(out, "%3d × %-3d  %3d   %8.0f ms   %12.0f ms        %3d   %6.0f ms\n", side, side, len(m.Hyps),
			ms(tr), ms(tf), r.Iterations, ms(tf)/float64(r.Iterations))
	}
	return nil
}

func ms(d time.Duration) float64 { return float64(d.Microseconds()) / 1000 }

// DefaultTau is the temperature fitted by "seekfold study" (see README).
const DefaultTau = 0.8

func tauFlag(fs *flag.FlagSet) *float64 {
	return fs.Float64("tau", DefaultTau, "temperature for the drawn probability regions (0.2-2; 1 = raw posterior)")
}

func checkTau(t float64) error {
	if !(t >= 0.2 && t <= 2) {
		return errors.New("-tau must be in [0.2, 2]")
	}
	return nil
}
