package main

import (
	"cmp"
	"encoding/json"
	"errors"
	"fmt"
	"hash/maphash"
	"io"
	"log/slog"
	"maps"
	"net/http"
	"net/url"
	"os"
	"regexp"
	"slices"
	"strings"
	"sync"
	"text/tabwriter"
	"time"
)

// visitors counts who comes to the demo, by day. It keeps only totals. To know a visitor again
// on the same day, it holds a hash in memory of the address, and of the browser and language that
// each request names. The secret for it is new each day and is never written anywhere.
type visitors struct {
	path string

	mu      sync.Mutex
	secret  maphash.Seed
	today   map[uint64]person
	from    map[uint64]int // different browsers, by address
	online  int            // pages
	changed bool
	days    []day // the last one is today
}

type person struct {
	last  time.Time // when the last page was opened or closed
	open  int       // pages
	wrote bool
}

type day struct {
	Day      string
	Visitors int            // different people, as well as that can be told
	Visits   int            // a new one starts after half an hour away
	Wrote    int            // visitors who changed something
	Online   int            // the most pages open at once
	Regions  map[string]int // visits, by the region of Fly.io where they come in
	Sites    map[string]int // visits, by the site with the link
}

const (
	mostKnown = 50_000 // visitors of one day; the ones after that aren't counted
	mostAlike = 20     // of them with the same address
	mostNames = 40     // of sites in a day, and of regions; the rest is counted together
	mostDays  = 400
	away      = 30 * time.Minute
	rest      = "others"
	direct    = "no link, or not said"
)

var (
	// Programs that say what they are, but not phones from Cubot. Most others never open the live updates, so they don't count.
	robot = regexp.MustCompile(`(?i)[^u]bot\b|crawl|spider|preview|headless|lighthouse|monitor`)
	host  = regexp.MustCompile(`^[a-z0-9.-]{1,60}$`)
)

func openVisitors(path string) *visitors {
	v := &visitors{path: path}
	days, err := readDays(path)
	if err != nil { // no reason to stop the demo
		slog.Warn("reading the visitors failed, counting starts again", "error", err)
		os.Rename(path, path+".broken")
	}
	v.days = days
	return v
}

func readDays(path string) (days []day, err error) {
	b, err := os.ReadFile(path)
	if errors.Is(err, os.ErrNotExist) {
		return nil, nil
	}
	if err == nil {
		err = json.Unmarshal(b, &days)
	}
	if err != nil {
		return nil, err
	}
	return days, nil
}

// now is the day to count in. A new one starts with who is there already.
func (v *visitors) now(at time.Time) *day {
	name := at.UTC().Format(time.DateOnly)
	n := len(v.days)
	if n == 0 || v.days[n-1].Day != name {
		v.days = append(v.days, day{Day: name, Online: v.online, Regions: map[string]int{}, Sites: map[string]int{}})
		v.days = v.days[max(0, len(v.days)-mostDays):]
		v.today, v.changed = nil, true
	}
	if v.today == nil {
		v.today, v.from, v.secret = map[uint64]person{}, map[uint64]int{}, maphash.MakeSeed()
	}
	return &v.days[len(v.days)-1]
}

// hash is the same for the same texts on the same day.
func (v *visitors) hash(texts ...string) uint64 {
	var h maphash.Hash
	h.SetSeed(v.secret)
	for _, s := range texts {
		h.WriteString(s)
		h.WriteByte(0)
	}
	return h.Sum64()
}

func (v *visitors) who(r *http.Request, address string) uint64 {
	return v.hash(address, r.UserAgent(), r.Header.Get("Accept-Language"))
}

// site is the name of the site whose link was followed to a page.
func site(r *http.Request) string {
	u, err := url.Parse(r.Referer())
	if err != nil {
		return direct
	}
	name := strings.TrimPrefix(strings.ToLower(u.Hostname()), "www.")
	if !host.MatchString(name) || name == strings.ToLower(strings.Split(r.Host, ":")[0]) {
		return direct
	}
	return name
}

func count(in map[string]int, name string) {
	if _, ok := in[name]; !ok && len(in) >= mostNames {
		name = rest
	}
	in[name]++
}

const uncounted = "uncounted" // the cookie

// leaveOut keeps the visits of this browser out of the count from now on.
func leaveOut(w http.ResponseWriter, r *http.Request) {
	// Browsers keep a cookie for 400 days at most.
	http.SetCookie(w, &http.Cookie{Name: uncounted, Value: "1", Path: "/", MaxAge: 400 * 24 * 60 * 60, HttpOnly: true, SameSite: http.SameSiteLaxMode, Secure: r.Header.Get("X-Forwarded-Proto") == "https"})
	w.Header().Set("Content-Type", "text/html; charset=utf-8")
	w.Header().Set("Cache-Control", "no-store")
	w.Header().Set("Referrer-Policy", "no-referrer")
	io.WriteString(w, `<!doctype html><meta charset="utf-8"><meta name="viewport" content="width=device-width"><title>Boardie</title><h1>You’re not counted</h1><p>The demo leaves out your visits with this browser for the next 400 days. <a href="/b/DEMO">Open the demo</a></p>`)
}

// isOurs says whether a request comes from somebody who left themselves out, or from our own checks.
func isOurs(r *http.Request) bool {
	_, err := r.Cookie(uncounted)
	return err == nil || r.Header.Get("X-Demo-Check") != ""
}

// came counts a visitor whose page has started to follow the board. It says whether they count,
// and then left has to be called too, with the hash.
func (v *visitors) came(r *http.Request, address, site string, at time.Time) (hash uint64, counts bool) {
	if isOurs(r) || robot.MatchString(r.UserAgent()) {
		return 0, false
	}
	v.mu.Lock()
	defer v.mu.Unlock()
	d := v.now(at)
	v.online++
	v.changed = true
	d.Online = max(d.Online, v.online)
	k := v.who(r, address)
	who, known := v.today[k]
	if !known {
		// Anybody can make up names of browsers.
		at := v.hash(address)
		if len(v.today) >= mostKnown || v.from[at] >= mostAlike {
			return k, true
		}
		v.from[at]++
		d.Visitors++
	}
	if !known || who.open == 0 && at.Sub(who.last) > away {
		d.Visits++
		region := r.Header.Get("Fly-Region")
		if !host.MatchString(region) {
			region = rest
		}
		count(d.Regions, region)
		count(d.Sites, cmp.Or(site, direct))
	}
	who.last = at
	who.open++
	v.today[k] = who
	return k, true
}

func (v *visitors) left(hash uint64, at time.Time) {
	v.mu.Lock()
	defer v.mu.Unlock()
	v.now(at)
	v.online--
	if who, ok := v.today[hash]; ok { // not after midnight
		who.last = at
		who.open--
		v.today[hash] = who
	}
}

// wrote counts a visitor who changes something, once a day.
func (v *visitors) wrote(r *http.Request, address string, at time.Time) {
	if isOurs(r) { // someone who counts can look the same
		return
	}
	v.mu.Lock()
	defer v.mu.Unlock()
	d := v.now(at)
	k := v.who(r, address)
	if who, ok := v.today[k]; ok && !who.wrote {
		who.wrote = true
		v.today[k] = who
		d.Wrote++
		v.changed = true
	}
}

func (v *visitors) save() error {
	v.mu.Lock()
	if !v.changed {
		v.mu.Unlock()
		return nil
	}
	b, err := json.Marshal(v.days)
	v.changed = false
	v.mu.Unlock()
	if err == nil {
		err = os.WriteFile(v.path+".new", b, 0o600)
	}
	if err == nil {
		err = os.Rename(v.path+".new", v.path)
	}
	if err != nil {
		v.mu.Lock()
		v.changed = true // try again
		v.mu.Unlock()
	}
	return err
}

var regions = map[string]string{
	"ams": "Amsterdam", "arn": "Stockholm", "bom": "Mumbai", "cdg": "Paris", "dfw": "Dallas",
	"ewr": "New Jersey", "fra": "Frankfurt", "gru": "Sao Paulo", "iad": "Virginia",
	"jnb": "Johannesburg", "lax": "Los Angeles", "lhr": "London", "nrt": "Tokyo", "ord": "Chicago",
	"sin": "Singapore", "sjc": "San Jose", "syd": "Sydney", "yyz": "Toronto",
}

// show writes the last days as a table.
func show(out io.Writer, days []day, last int) error {
	days = days[max(0, len(days)-last):]
	if len(days) == 0 {
		_, err := fmt.Fprintln(out, "Nobody has been counted yet.")
		return err
	}
	w := tabwriter.NewWriter(out, 0, 0, 3, ' ', 0)
	fmt.Fprintln(w, "Day (UTC)\tVisitors\tVisits\tChanged something\tMost pages open")
	from, sites := map[string]int{}, map[string]int{}
	var all day
	for _, d := range days {
		fmt.Fprintf(w, "%s\t%d\t%d\t%d\t%d\n", d.Day, d.Visitors, d.Visits, d.Wrote, d.Online)
		all.Visitors, all.Visits, all.Wrote, all.Online = all.Visitors+d.Visitors, all.Visits+d.Visits, all.Wrote+d.Wrote, max(all.Online, d.Online)
		for k, n := range d.Regions {
			from[cmp.Or(regions[k], k)] += n
		}
		for k, n := range d.Sites {
			sites[k] += n
		}
	}
	fmt.Fprintf(w, "All\t%d\t%d\t%d\t%d\n", all.Visitors, all.Visits, all.Wrote, all.Online)
	for _, t := range []struct {
		name string
		of   map[string]int
	}{{"Nearest region", from}, {"Link on", sites}} {
		fmt.Fprintf(w, "\n%s\tVisits\n", t.name)
		names := slices.SortedFunc(maps.Keys(t.of), func(a, b string) int {
			return cmp.Or(cmp.Compare(t.of[b], t.of[a]), cmp.Compare(a, b))
		})
		for _, k := range names {
			fmt.Fprintf(w, "%s\t%d\n", k, t.of[k])
		}
	}
	return w.Flush()
}
