// Command notices writes the license notices of everything that ends up in a program, as
// most licenses ask for. It fails when one is missing or unknown, so that someone looks.
//
//	go run ./scripts/notices -web -o internal/web/dist/licenses.txt ./cmd/boardie
package main

import (
	"bytes"
	_ "embed"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
)

// part is a module or a package, with the texts that came with it.
type part struct {
	name, version, link string
	kinds               []string
	texts               []text
}

type text struct {
	body string
	main bool // the license itself, not a notice or an extra
}

// known tells licenses apart by words that only they have. All of them can be used in
// something under the AGPL. Check that before adding one.
var known = []struct{ name, words string }{
	{"Apache-2.0", "Apache License Version 2.0"},
	{"BSD", "Redistribution and use in source and binary forms"},
	{"CC0-1.0", "CC0 1.0 Universal"},
	{"ISC", "Permission to use, copy, modify, and/or distribute this software for any purpose"},
	{"ISC", "Permission to use, copy, modify, and distribute this software for any purpose"},
	{"MIT", "Permission is hereby granted, free of charge, to any person obtaining a copy"},
	{"MPL-2.0", "Mozilla Public License Version 2.0"},
	{"MPL-2.0", "Mozilla Public License, version 2.0"},
	{"OFL-1.1", "SIL OPEN FONT LICENSE Version 1.1"},
	{"Public domain", "The author disclaims copyright to this source code"},
}

// Its package says MIT but comes without the text, which is from its repository.
//
//go:embed lobehub-icons.txt
var lobehub string

var (
	file    = regexp.MustCompile(`(?i)^(un)?(licen[cs]e|copying|notice|patents)([-.].*)?$`)
	license = regexp.MustCompile(`(?i)^(un)?(licen[cs]e|copying)(\.(txt|md))?$`)
)

func main() {
	out := flag.String("o", "", "file to write, or nothing to only check")
	web := flag.Bool("web", false, "also the web app, from web/node_modules")
	targets := flag.String("for", "linux/amd64,linux/arm64", "systems the program is built for")
	flag.Parse()
	if err := run(*out, *web, strings.Split(*targets, ","), flag.Args()); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}

func run(out string, web bool, targets, programs []string) error {
	parts, err := modules(targets, programs)
	if err != nil {
		return err
	}
	if web {
		more, err := packages("web")
		if err != nil {
			return err
		}
		parts = append(parts, more...)
	}
	var wrong []error
	for i, p := range parts {
		if len(p.texts) == 0 {
			wrong = append(wrong, fmt.Errorf("%s %s has no license file", p.name, p.version))
			continue
		}
		for _, t := range p.texts {
			k := kinds(t.body)
			if t.main && len(k) == 0 {
				wrong = append(wrong, fmt.Errorf("a license of %s %s isn't one that scripts/notices knows", p.name, p.version))
			}
			for _, k := range k {
				if !slices.Contains(parts[i].kinds, k) {
					parts[i].kinds = append(parts[i].kinds, k)
				}
			}
		}
		slices.Sort(parts[i].kinds)
	}
	if len(wrong) > 0 {
		return errors.Join(wrong...)
	}
	b := write(parts)
	fmt.Fprintf(os.Stderr, "License notices of %d parts, %d KB\n", len(parts), len(b)/1024)
	if out == "" {
		return nil
	}
	if err := os.MkdirAll(filepath.Dir(out), 0o755); err != nil {
		return err
	}
	return os.WriteFile(out, b, 0o644)
}

func kinds(body string) (out []string) {
	all := strings.ToLower(strings.Join(strings.Fields(body), " "))
	for _, k := range known {
		if strings.Contains(all, strings.ToLower(k.words)) && !slices.Contains(out, k.name) {
			out = append(out, k.name)
		}
	}
	return out
}

// modules lists the Go modules that the programs are made of, and Go itself.
func modules(targets, programs []string) ([]part, error) {
	type pkg struct {
		Dir    string
		Module *struct {
			Path, Version, Dir string
			Main               bool
		}
	}
	found := map[string]*part{}
	seen := map[string]bool{}
	for _, t := range targets {
		system, arch, _ := strings.Cut(t, "/")
		cmd := exec.Command("go", append([]string{"list", "-deps", "-json=Dir,Module"}, programs...)...)
		cmd.Env = append(os.Environ(), "CGO_ENABLED=0", "GOOS="+system, "GOARCH="+arch)
		cmd.Stderr = os.Stderr
		b, err := cmd.Output()
		if err != nil {
			return nil, fmt.Errorf("go list: %w", err)
		}
		for d := json.NewDecoder(bytes.NewReader(b)); ; {
			var p pkg
			if err := d.Decode(&p); errors.Is(err, io.EOF) {
				break
			} else if err != nil {
				return nil, err
			}
			m := p.Module
			if m == nil || m.Main {
				continue
			}
			it := found[m.Path]
			if it == nil {
				it = &part{name: m.Path, version: m.Version, link: "https://pkg.go.dev/" + m.Path + "@" + m.Version}
				found[m.Path] = it
			}
			// Code taken from elsewhere has its own license in its folder.
			for dir := p.Dir; len(dir) >= len(m.Dir); dir = filepath.Dir(dir) {
				if seen[dir] {
					break
				}
				seen[dir] = true
				texts, err := read(dir)
				if err != nil {
					return nil, err
				}
				it.texts = append(it.texts, texts...)
			}
		}
	}
	root, err := exec.Command("go", "env", "GOROOT", "GOVERSION").Output()
	if err != nil {
		return nil, err
	}
	dir, version, _ := strings.Cut(strings.TrimSpace(string(root)), "\n")
	texts, err := read(dir)
	if err != nil {
		return nil, err
	}
	version = strings.TrimPrefix(version, "go")
	out := []part{{name: "Go", version: version, link: "https://go.dev", texts: texts}}
	for _, name := range sorted(found) {
		out = append(out, *found[name])
	}
	return out, nil
}

// packages lists what the web app is made of: everything in the lock file that isn't only
// for development, and the few lines that Vite adds to load a part of the app.
func packages(web string) ([]part, error) {
	b, err := os.ReadFile(filepath.Join(web, "package-lock.json"))
	if err != nil {
		return nil, err
	}
	var lock struct {
		Packages map[string]struct {
			Version string
			Dev     bool
		}
	}
	if err := json.Unmarshal(b, &lock); err != nil {
		return nil, err
	}
	var out []part
	for _, at := range sorted(lock.Packages) {
		p := lock.Packages[at]
		_, name, ok := strings.Cut(at, "node_modules/")
		if !ok || p.Dev && name != "vite" {
			continue
		}
		texts, err := read(filepath.Join(web, at))
		if err != nil {
			return nil, err
		}
		if name == "vite" { // the rest is about what Vite itself is made of
			for i := range texts {
				texts[i].body, _, _ = strings.Cut(texts[i].body, "# Licenses of bundled dependencies")
			}
		}
		if name == "@lobehub/icons-static-svg" && len(texts) == 0 {
			texts = []text{{lobehub, true}}
		}
		out = append(out, part{name: name, version: p.Version, link: "https://www.npmjs.com/package/" + name + "/v/" + p.Version, texts: texts})
	}
	return out, nil
}

// read returns the license files in a folder, and in its LICENSES folder if it has one.
func read(dir string) (out []text, err error) {
	entries, err := os.ReadDir(dir)
	if err != nil {
		return nil, err
	}
	for _, e := range entries {
		at := filepath.Join(dir, e.Name())
		switch {
		case e.IsDir() && e.Name() == "LICENSES":
			more, err := os.ReadDir(at)
			if err != nil {
				return nil, err
			}
			for _, m := range more {
				b, err := os.ReadFile(filepath.Join(at, m.Name()))
				if err != nil {
					return nil, err
				}
				out = append(out, text{string(b), false})
			}
		case !e.IsDir() && file.MatchString(e.Name()) && filepath.Ext(e.Name()) != ".go":
			b, err := os.ReadFile(at)
			if err != nil {
				return nil, err
			}
			out = append(out, text{string(b), license.MatchString(e.Name())})
		}
	}
	return out, nil
}

// write lists the parts, then each text once with the parts it belongs to.
func write(parts []part) []byte {
	var b bytes.Buffer
	b.WriteString("Boardie is free software under the GNU Affero General Public License, version 3 or later:\n" +
		"https://github.com/ubermuda/boardie\n\n" +
		"It contains the software below, by others and under their own licenses. The source code\n" +
		"of each is at the address next to it.\n\n")
	var order []string
	owners, texts := map[string][]string{}, map[string]string{}
	for _, p := range parts {
		fmt.Fprintf(&b, "%s %s (%s)\n  %s\n", p.name, p.version, strings.Join(p.kinds, ", "), p.link)
		for _, t := range p.texts {
			key := strings.Join(strings.Fields(t.body), " ")
			if key == "" {
				continue
			}
			if texts[key] == "" {
				order = append(order, key)
				texts[key] = strings.Trim(strings.ReplaceAll(t.body, "\r\n", "\n"), "\n")
			}
			if !slices.Contains(owners[key], p.name) {
				owners[key] = append(owners[key], p.name)
			}
		}
	}
	for _, key := range order {
		fmt.Fprintf(&b, "\n%s\n%s\n\n%s\n", strings.Repeat("=", 80), strings.Join(owners[key], "\n"), texts[key])
	}
	return b.Bytes()
}

func sorted[V any](m map[string]V) []string {
	out := make([]string, 0, len(m))
	for k := range m {
		out = append(out, k)
	}
	slices.Sort(out)
	return out
}
