package main

import (
	"bytes"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func example(t *testing.T) string {
	t.Helper()
	var b bytes.Buffer
	if err := run([]string{"example", "-seed", "11"}, &b); err != nil {
		t.Fatal(err)
	}
	// Shrink the plan so the end-to-end test stays quick.
	s := strings.Replace(b.String(), `"periods": 4`, `"periods": 2`, 1)
	s = strings.Replace(s, `"effort": [
   24,
   24,
   24,
   24
  ]`, `"effort": [24, 24]`, 1)
	p := filepath.Join(t.TempDir(), "s.json")
	if err := os.WriteFile(p, []byte(s), 0o600); err != nil {
		t.Fatal(err)
	}
	return p
}

func TestCommands(t *testing.T) {
	f := example(t)
	dir := filepath.Dir(f)
	for _, args := range [][]string{
		{"check", f}, {"map", f, "-segments"}, {"update", f}, {"plan", f, "-samples", "5"},
		{"score", f, "-x", "24", "-y", "24"}, {"report", f, "-o", filepath.Join(dir, "r.html")}, {"help"},
	} {
		var b bytes.Buffer
		if err := run(args, &b); err != nil {
			if args[0] == "score" && strings.Contains(err.Error(), "passable") {
				continue
			}
			t.Fatalf("%v: %v", args, err)
		}
		if b.Len() == 0 {
			t.Fatalf("%v printed nothing", args)
		}
	}
}

func TestRefusals(t *testing.T) {
	f := example(t)
	dir := filepath.Dir(f)
	link := filepath.Join(dir, "l.html")
	_ = os.Symlink(f, link)
	for _, args := range [][]string{
		{"nope"}, {"map"}, {"map", f, f}, {"plan", f, "-samples", "100000"}, {"plan", f, "-sigma", "NaN"},
		{"report", f, "-o", filepath.Join(dir, "r.txt")}, {"report", f, "-o", link},
		{"report", f, "-o", filepath.Join(dir, "missing", "r.html")}, {"score", f, "-x", "-3", "-y", "0"},
		{"study", "-n", "0"}, {"map", filepath.Join(dir, "absent.json")},
	} {
		if err := run(args, &bytes.Buffer{}); err == nil {
			t.Fatalf("%v accepted", args)
		}
	}
	if b, _ := os.ReadFile(f); len(b) == 0 {
		t.Fatal("symlink target was overwritten")
	}
}
