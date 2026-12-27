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
// on the same day, it holds a hash of the address in memory, made with a secret that is new each
// day and is never written anywhere.
type visitors struct {
	path string

	mu      sync.Mutex
	secret  maphash.Seed
	today   map[uint64]person
	online  int // pages
	changed bool
	days    []day // the last one is today
}

type person struct {
	last  time.Time // when the last page was opened or closed
	wrote bool
}

type day struct {
	Day      string
	Visitors int            // different addresses
	Visits   int            // a new one starts after half an hour away
	Wrote    int            // visitors who changed something
	Online   int            // the most pages open at once
	Regions  map[string]int // visits, by the region of Fly.io where they come in
	Sites    map[string]int // visits, by the site with the link
}

const (
	mostKnown = 50_000 // visitors of one day; the ones after that aren't counted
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
		v.today, v.secret = map[uint64]person{}, maphash.MakeSeed()
	}
	return &v.days[len(v.days)-1]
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

// came counts a visitor whose page has started to follow the board. It says whether they count,
// and then left has to be called too.
func (v *visitors) came(r *http.Request, address, site string, others bool, at time.Time) bool {
	// Our own checks send this header.
	if r.Header.Get("X-Demo-Check") != "" || robot.MatchString(r.UserAgent()) {
		return false
	}
	v.mu.Lock()
	defer v.mu.Unlock()
	d := v.now(at)
	v.online++
	v.changed = true
	d.Online = max(d.Online, v.online)
	k := maphash.String(v.secret, address)
	who, known := v.today[k]
	if !known {
		if len(v.today) >= mostKnown {
			return true
		}
		d.Visitors++
	}
	if !known || !others && at.Sub(who.last) > away {
		d.Visits++
		region := r.Header.Get("Fly-Region")
		if !host.MatchString(region) {
			region = rest
		}
		count(d.Regions, region)
		count(d.Sites, cmp.Or(site, direct))
	}
	who.last = at
	v.today[k] = who
	return true
}

func (v *visitors) left(address string, at time.Time) {
	v.mu.Lock()
	defer v.mu.Unlock()
	v.now(at)
	v.online--
	k := maphash.String(v.secret, address)
	if who, ok := v.today[k]; ok {
		who.last = at
		v.today[k] = who
	}
}

// wrote counts a visitor who changes something, once a day.
func (v *visitors) wrote(address string, at time.Time) {
	v.mu.Lock()
	defer v.mu.Unlock()
	d := v.now(at)
	k := maphash.String(v.secret, address)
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
