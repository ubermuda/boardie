// Load puts a copy of the public demo under load, in a container as small as its server on
// Fly.io. README.md in this folder says how to use it.
// It starts the container, plays Fly.io's processor limit, and acts like browsers do:
// each visitor opens the page, follows the live updates, and connects again when they stop.
package main

import (
	"bufio"
	"bytes"
	"compress/gzip"
	"encoding/json"
	"flag"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"os/exec"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

var (
	image    = flag.String("image", "demo140", "image to test")
	envs     = flag.String("env", "", "more settings for the container, with spaces between them")
	counts   = flag.String("visitors", "200,500,1000,2000", "how many visitors, one step after the other")
	memory   = flag.Int("mb", 215, "memory of the container. Of Fly.io's 256 MB, Linux itself takes about 40")
	balance  = flag.Float64("balance", 500, "seconds of full speed that Fly.io lets the server save up, at the start")
	changes  = flag.Int("changes", 20, "changes to make in each step")
	every    = flag.Duration("every", time.Second, "time between two changes")
	visits   = flag.Int("visits", 100, "whole first visits to count the cost of, 0 for none")
	reset    = flag.Bool("reset", false, "at the end, wait for the board to start again, and see everybody come back")
	idle     = flag.Duration("idle", 0, "at the end of each step, count what it costs when nothing happens for this long")
	settle   = flag.Duration("settle", 5*time.Second, "rest before each step")
	stalled  = flag.Int("stalled", 0, "at the end, this many ask for a card with a lot on it and never take the answer")
	jsonLine = flag.Bool("json", false, "print each step as JSON too")
	port     = flag.Int("port", 8190, "port on this computer")
)

const name = "boardie-load"

var base string

func must(err error) {
	if err != nil {
		fmt.Fprintln(os.Stderr, "load:", err)
		exec.Command("docker", "rm", "-f", name).Run()
		os.Exit(1)
	}
}

// --- the container, and what Linux says about it

type box struct{ id, cpu, mem string }

func startBox() *box {
	exec.Command("docker", "rm", "-f", name).Run()
	args := []string{"run", "-d", "--name", name, "--cpuset-cpus", "0", "--cpu-period", "80000", "--cpu-quota", "80000",
		"-m", fmt.Sprint(*memory, "m"), "--memory-swap", fmt.Sprint(*memory, "m"), "--ulimit", "nofile=20000:20000",
		"-p", fmt.Sprintf("127.0.0.1:%d:8080", *port), "-e", "DEMO_VISITORS=1000000", "-e", "DEMO_TRAFFIC_GB=100000"}
	// Never during a test, or right when it is wanted.
	args = append(args, "-e", "DEMO_RESET_MINUTES="+map[bool]string{true: "5", false: "50000"}[*reset])
	for _, e := range strings.Fields(*envs) {
		args = append(args, "-e", e)
	}
	out, err := exec.Command("docker", append(args, *image)...).CombinedOutput()
	if err != nil {
		must(fmt.Errorf("%s", out))
	}
	b := &box{id: strings.TrimSpace(string(out))}
	b.cpu, b.mem = "/sys/fs/cgroup/cpu/docker/"+b.id, "/sys/fs/cgroup/memory/docker/"+b.id
	if _, err := os.Stat(b.cpu); err != nil { // cgroup 2
		b.cpu = "/sys/fs/cgroup/system.slice/docker-" + b.id + ".scope"
		if _, err := os.Stat(b.cpu); err != nil {
			b.cpu = "/sys/fs/cgroup/docker/" + b.id
		}
		b.mem = b.cpu
	}
	// Straight to the container, so that docker's own proxy isn't part of the test.
	ip, err := exec.Command("docker", "inspect", "-f", "{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}", name).Output()
	must(err)
	base = strings.TrimSpace(string(ip)) + ":8080"
	for i := 0; ; i++ {
		if r, err := http.Get("http://" + base + "/api/v1/boards"); err == nil {
			r.Body.Close()
			if r.StatusCode == 200 {
				return b
			}
		}
		if i > 300 {
			out, _ := exec.Command("docker", "logs", name).CombinedOutput()
			must(fmt.Errorf("it doesn't start: %s", out))
		}
		time.Sleep(100 * time.Millisecond)
	}
}

func field(path, key string) (n float64) {
	b, _ := os.ReadFile(path)
	if key == "" {
		n, _ = strconv.ParseFloat(strings.TrimSpace(string(b)), 64)
		return n
	}
	for _, l := range strings.Split(string(b), "\n") {
		if f := strings.Fields(l); len(f) == 2 && f[0] == key {
			n, _ = strconv.ParseFloat(f[1], 64)
		}
	}
	return n
}

func (b *box) seconds() float64 {
	if s := field(strings.Replace(b.cpu, "/cpu/", "/cpuacct/", 1)+"/cpuacct.usage", ""); s > 0 {
		return s / 1e9
	}
	return field(b.cpu+"/cpu.stat", "usage_usec") / 1e6
}

// held is what can't be given back: everything but the cache of files.
func (b *box) held() float64 {
	if u := field(b.mem+"/memory.usage_in_bytes", ""); u > 0 {
		return (u - field(b.mem+"/memory.stat", "total_active_file") - field(b.mem+"/memory.stat", "total_inactive_file") + field(b.mem+"/memory.kmem.tcp.usage_in_bytes", "")) / 1e6
	}
	return (field(b.mem+"/memory.current", "") - field(b.mem+"/memory.stat", "file")) / 1e6
}

func (b *box) each() (out string) {
	pids, _ := os.ReadFile(b.mem + "/cgroup.procs")
	for _, p := range strings.Fields(string(pids)) {
		s, _ := os.ReadFile("/proc/" + p + "/status")
		comm, _ := os.ReadFile("/proc/" + p + "/comm")
		if m := regexp.MustCompile(`RssAnon:\s+(\d+)`).FindSubmatch(s); m != nil {
			kb, _ := strconv.Atoi(string(m[1]))
			out += fmt.Sprintf(" %s %d", strings.TrimSpace(string(comm)), kb/1000)
		}
	}
	return strings.TrimSpace(out)
}

func (b *box) alive() bool {
	out, _ := exec.Command("docker", "inspect", "-f", "{{.State.Running}}", name).Output()
	return strings.TrimSpace(string(out)) == "true"
}

// fly plays Fly.io's processor limit: 5 of every 80 ms, and up to all of them while what
// was saved up lasts.
func (b *box) fly(left *atomic.Int64) {
	quota := func(us int) {
		if f := b.cpu + "/cpu.cfs_quota_us"; exists(f) {
			os.WriteFile(f, []byte(strconv.Itoa(us)), 0o644)
		} else {
			os.WriteFile(b.cpu+"/cpu.max", []byte(fmt.Sprint(us, " 80000")), 0o644)
		}
	}
	full, last, at := true, b.seconds(), time.Now()
	saved := *balance
	for range time.Tick(80 * time.Millisecond) {
		now, t := b.seconds(), time.Now()
		saved = min(500, saved+t.Sub(at).Seconds()/16-(now-last))
		last, at = now, t
		left.Store(int64(saved * 1000))
		if saved <= 0 && full {
			full = false
			quota(5000)
		} else if saved > 0.05 && !full {
			full = true
			quota(80000)
		}
	}
}

func exists(f string) bool { _, err := os.Stat(f); return err == nil }

// --- the visitors

type crowd struct {
	b        *box
	live     atomic.Int64 // connected right now
	lost     atomic.Int64 // times that somebody lost the connection
	refused  atomic.Int64
	bytes    atomic.Int64
	resets   atomic.Int64
	mu       sync.Mutex
	arrived  map[int][]time.Time
	quit     chan struct{}
	visitors int
	seq      atomic.Int64
}

func address(i int) string { return fmt.Sprintf("10.%d.%d.%d", i>>16&255, i>>8&255, i&255) }

var plain = &http.Client{Timeout: 60 * time.Second, Transport: &http.Transport{MaxIdleConnsPerHost: 64, DisableCompression: true}}

func get(path string, who int, gz string) (int, []byte, error) {
	r, _ := http.NewRequest("GET", "http://"+base+path, nil)
	r.Header.Set("Fly-Client-IP", address(who))
	r.Header.Set("Accept-Encoding", gz)
	res, err := plain.Do(r)
	if err != nil {
		return 0, nil, err
	}
	defer res.Body.Close()
	b, err := io.ReadAll(res.Body)
	return res.StatusCode, b, err
}

var changed = regexp.MustCompile(`change-(\d+)-`)

// follow is one open page.
func (c *crowd) follow(who int, seen int64) {
	for tries := 0; ; tries++ {
		if tries > 0 {
			d := min(10*time.Second, 250*time.Millisecond<<min(tries-1, 6))
			select {
			case <-c.quit:
				return
			case <-time.After(d):
			}
			if s, _, err := get("/api/v1/session", who, "gzip"); err != nil || s != 200 {
				continue
			}
		}
		if c.stream(who, &seen) {
			tries = 0
		}
		select {
		case <-c.quit:
			return
		default:
			c.lost.Add(1)
		}
	}
}

func (c *crowd) stream(who int, seen *int64) (worked bool) {
	conn, err := net.DialTimeout("tcp", base, 30*time.Second)
	if err != nil {
		return false
	}
	defer conn.Close()
	stop := make(chan struct{})
	defer close(stop)
	go func() {
		select {
		case <-c.quit:
			conn.Close()
		case <-stop:
		}
	}()
	fmt.Fprintf(conn, "GET /api/v1/events?after=%d HTTP/1.1\r\nHost: %s\r\nFly-Client-IP: %s\r\nAccept: text/event-stream\r\nAccept-Encoding: gzip, deflate, br, zstd\r\n\r\n", *seen, base, address(who))
	conn.SetReadDeadline(time.Now().Add(60 * time.Second))
	res, err := http.ReadResponse(bufio.NewReaderSize(counter{conn, &c.bytes}, 2048), nil)
	if err != nil {
		return false
	}
	if res.StatusCode != 200 {
		c.refused.Add(1)
		return false
	}
	body := io.Reader(res.Body)
	if res.Header.Get("Content-Encoding") == "gzip" {
		if body, err = gzip.NewReader(body); err != nil {
			return false
		}
	}
	in := bufio.NewReaderSize(body, 2048)
	counted := false
	defer func() {
		if counted {
			c.live.Add(-1)
		}
	}()
	kind := ""
	for {
		conn.SetReadDeadline(time.Now().Add(35 * time.Second)) // as the app does
		l, err := in.ReadBytes('\n')
		if err != nil {
			if os.Getenv("WHY") != "" && who%50 == 0 {
				fmt.Println("  lost", who, err, kind)
			}
			return counted
		}
		switch {
		case bytes.HasPrefix(l, []byte("event: ")):
			kind = strings.TrimSpace(string(l[7:]))
			if !counted {
				counted = true
				c.live.Add(1)
			}
		case bytes.HasPrefix(l, []byte("id: ")):
			*seen, _ = strconv.ParseInt(strings.TrimSpace(string(l[4:])), 10, 64)
		case bytes.HasPrefix(l, []byte("data: ")) && kind == "change":
			if m := changed.FindSubmatch(l); m != nil {
				n, _ := strconv.Atoi(string(m[1]))
				at := time.Now()
				c.mu.Lock()
				c.arrived[n] = append(c.arrived[n], at)
				c.mu.Unlock()
			}
		case bytes.HasPrefix(l, []byte("data: ")) && kind == "reset":
			var v struct{ Seq int64 }
			json.Unmarshal(l[6:], &v)
			*seen = v.Seq
			c.resets.Add(1)
			go func() { get("/api/v1/boards/DEMO", who, "gzip"); get("/api/v1/boards", who, "gzip") }()
		}
	}
}

// counter counts what comes in over the network.
type counter struct {
	net.Conn
	n *atomic.Int64
}

func (c counter) Read(b []byte) (int, error) {
	n, err := c.Conn.Read(b)
	c.n.Add(int64(n))
	return n, err
}

func percentile(d []time.Duration, p float64) time.Duration {
	if len(d) == 0 {
		return -1
	}
	return d[min(len(d)-1, int(float64(len(d))*p))]
}

func ms(d time.Duration) string {
	if d < 0 {
		return "-"
	}
	return fmt.Sprintf("%.0f", float64(d)/1e6)
}

var seqIn = regexp.MustCompile(`"seq":(\d+)`)

func main() {
	flag.Parse()
	b := startBox()
	defer exec.Command("docker", "rm", "-f", name).Run()
	var left atomic.Int64
	go b.fly(&left)
	time.Sleep(3 * time.Second)

	_, board, err := get("/api/v1/boards/DEMO", 0, "identity")
	must(err)
	var v struct {
		Cards []struct{ ID string }
	}
	must(json.Unmarshal(board, &v))
	var page []byte
	fmt.Printf("%s %s: %d MB, %.0f s of full speed saved up\n", *image, *envs, *memory, *balance)
	fmt.Printf("nobody there: %.0f MB held (%s)\n", b.held(), b.each())

	if *visits > 0 {
		_, page, err = get("/b/DEMO", 0, "identity")
		must(err)
		files := []string{}
		for _, m := range regexp.MustCompile(`/assets/[A-Za-z0-9_.-]+|/demo\.css|/icon\.svg`).FindAllString(string(page), -1) {
			if !slices.Contains(files, m) {
				files = append(files, m)
			}
		}
		// The app gets the rest of itself after the page.
		for _, f := range files {
			if strings.HasSuffix(f, ".js") {
				_, js, _ := get(f, 0, "identity")
				for _, m := range regexp.MustCompile(`[a-z]+-[A-Za-z0-9_-]{8}\.(js|css)`).FindAllString(string(js), -1) {
					if !slices.Contains(files, "/assets/"+m) {
						files = append(files, "/assets/"+m)
					}
				}
			}
		}
		cost := func(paths []string) (ms, kb float64) {
			c0, n := b.seconds(), 0
			for i := range *visits {
				for _, p := range paths {
					s, body, err := get(p, 1_000_000+i, "gzip, deflate, br, zstd")
					if err != nil || s != 200 {
						fmt.Println("  a visit failed:", p, s, err)
					}
					n += len(body)
				}
			}
			return (b.seconds() - c0) * 1000 / float64(*visits), float64(n) / 1000 / float64(*visits)
		}
		m1, k1 := cost([]string{"/b/DEMO"})
		m2, k2 := cost([]string{"/api/v1/boards", "/api/v1/boards/DEMO/activity?unseen=true"})
		m3, k3 := cost(files)
		fmt.Printf("a first visit: page %.2f ms of processor and %.1f KB, API %.2f ms and %.1f KB, %d files %.2f ms and %.1f KB\n", m1, k1, m2, k2, len(files), m3, k3)
	}

	c := &crowd{b: b, arrived: map[int][]time.Time{}, quit: make(chan struct{})}
	_, page, _ = get("/api/v1/boards/DEMO", 0, "identity")
	if m := seqIn.FindSubmatch(page); m != nil {
		s, _ := strconv.ParseInt(string(m[1]), 10, 64)
		c.seq.Store(s)
	}
	fmt.Println("visitors | connected | MB held (each program) | peak MB | change reaches everyone: median, 95%, last ms | missed | ms of processor per change | KB each per change | idle % | seconds left | lost")
	n := 0
	for _, s := range strings.Split(*counts, ",") {
		want, _ := strconv.Atoi(s)
		began, c0 := time.Now(), b.seconds()
		for c.visitors < want {
			for range 20 {
				if c.visitors < want {
					c.visitors++
					go c.follow(c.visitors, c.seq.Load())
				}
			}
			time.Sleep(20 * time.Millisecond)
		}
		for i := 0; i < 600 && int(c.live.Load()) < want && b.alive(); i++ {
			time.Sleep(100 * time.Millisecond)
		}
		joined, joinCost := time.Since(began), b.seconds()-c0
		time.Sleep(*settle)
		var peak atomic.Int64
		stop := make(chan struct{})
		go func() {
			for {
				select {
				case <-stop:
					return
				case <-time.After(100 * time.Millisecond):
					peak.Store(max(peak.Load(), int64(b.held())))
				}
			}
		}()
		idlePart := 0.0
		if *idle > 0 {
			c1 := b.seconds()
			time.Sleep(*idle)
			idlePart = (b.seconds() - c1) / idle.Seconds() * 100
		}
		lost0 := c.lost.Load()
		c1, b1 := b.seconds(), c.bytes.Load()
		first := n + 1
		sent := map[int]time.Time{}
		failed := 0
		at := time.Now()
		for range *changes {
			n++
			sent[n] = time.Now()
			body := fmt.Sprintf(`{"title":"change-%d-"}`, n)
			r, _ := http.NewRequest("PATCH", "http://"+base+"/api/v1/cards/"+v.Cards[n%len(v.Cards)].ID, strings.NewReader(body))
			r.Header.Set("Content-Type", "application/json")
			r.Header.Set("Fly-Client-IP", address(2_000_000+n))
			go func() {
				res, err := plain.Do(r)
				if err != nil || res.StatusCode != 200 {
					if os.Getenv("WHY") != "" {
						fmt.Println("  change", n, err, res)
					}
					failed++
				}
				if err == nil {
					io.Copy(io.Discard, res.Body)
					res.Body.Close()
				}
			}()
			at = at.Add(*every)
			time.Sleep(time.Until(at))
		}
		for range 100 { // the last one may be on its way
			c.mu.Lock()
			got := len(c.arrived[n])
			c.mu.Unlock()
			if got >= want {
				break
			}
			time.Sleep(100 * time.Millisecond)
		}
		close(stop)
		spent, kb := b.seconds()-c1, float64(c.bytes.Load()-b1)/1000
		took := time.Since(at.Add(-time.Duration(*changes) * *every)).Seconds()
		spent -= idlePart / 100 * took
		var all, lasts []time.Duration
		missed := 0
		c.mu.Lock()
		for i := first; i <= n; i++ {
			var last time.Duration
			for _, a := range c.arrived[i] {
				d := a.Sub(sent[i])
				all, last = append(all, d), max(last, d)
			}
			missed += max(0, want-len(c.arrived[i]))
			lasts = append(lasts, last)
			delete(c.arrived, i)
		}
		c.mu.Unlock()
		slices.Sort(all)
		slices.Sort(lasts)
		fmt.Printf("%8d | %9d | %.0f (%s) | %d | %s, %s, %s | %d | %.1f | %.2f | %.1f | %.0f | %d\n", want, c.live.Load(), b.held(), b.each(), peak.Load(),
			ms(percentile(all, .5)), ms(percentile(all, .95)), ms(lasts[len(lasts)-1]), missed, spent*1000/float64(*changes), kb/float64(want)/float64(*changes), idlePart, float64(left.Load())/1000, c.lost.Load()-lost0)
		fmt.Printf("         | joined in %.1f s, %.2f ms of processor each%s\n", joined.Seconds(), joinCost*1000/float64(max(1, want)), map[bool]string{true: fmt.Sprint(", changes refused: ", failed)}[failed > 0])
		if *jsonLine {
			json.NewEncoder(os.Stdout).Encode(map[string]any{"image": *image, "env": *envs, "visitors": want, "mb": b.held(), "peak": peak.Load(), "p50": float64(percentile(all, .5)) / 1e6, "p95": float64(percentile(all, .95)) / 1e6, "last": float64(lasts[len(lasts)-1]) / 1e6, "missed": missed, "msPerChange": spent * 1000 / float64(*changes), "idle": idlePart, "balance": float64(left.Load()) / 1000})
		}
		if !b.alive() || int(c.live.Load()) < want*9/10 {
			out, _ := exec.Command("docker", "logs", "--tail", "4", name).CombinedOutput()
			oom, _ := exec.Command("docker", "inspect", "-f", "out of memory: {{.State.OOMKilled}}", name).Output()
			fmt.Printf("this was too many. %s%s\n", oom, out)
			break
		}
	}
	if *reset && b.alive() {
		wait := time.Until(time.Now().Truncate(5 * time.Minute).Add(5 * time.Minute))
		fmt.Printf("waiting %.0f s for the board to start again\n", wait.Seconds())
		time.Sleep(wait - 500*time.Millisecond)
		c0, before, peak, low := b.seconds(), c.lost.Load(), 0.0, c.live.Load()
		began := time.Now()
		var back time.Duration
		for time.Since(began) < 40*time.Second {
			peak = max(peak, b.held())
			l := c.live.Load()
			low = min(low, l)
			if l >= int64(c.visitors) && (c.lost.Load() > before || c.resets.Load() > 0) {
				if back == 0 {
					back = time.Since(began) - 500*time.Millisecond
				}
			} else {
				back = 0
			}
			time.Sleep(50 * time.Millisecond)
		}
		fmt.Printf("after the reset: everybody back %.1f s after the hour, at the lowest %d connected, %.0f MB at most, %.1f s of processor, running: %v, lost %d, told to start over %d\n", back.Seconds(), low, peak, b.seconds()-c0, b.alive(), c.lost.Load()-before, c.resets.Load())
	}
	close(c.quit)
	if *stalled > 0 && b.alive() {
		b.stall(v.Cards[0].ID, *stalled)
	}
	time.Sleep(200 * time.Millisecond)
}

// stall fills one card, asks for it many times from many addresses without taking the answers,
// and looks whether somebody else still gets the board.
func (b *box) stall(card string, n int) {
	text := strings.Repeat("🌱", 1990)
	for i := range 300 {
		r, _ := http.NewRequest("POST", "http://"+base+"/api/v1/cards/"+card+"/comments", strings.NewReader(`{"text":"`+text+`"}`))
		r.Header.Set("Content-Type", "application/json")
		r.Header.Set("Fly-Client-IP", address(3_000_000+i))
		if res, err := plain.Do(r); err == nil {
			res.Body.Close()
		}
		time.Sleep(50 * time.Millisecond) // as fast as the demo takes changes
	}
	var open []net.Conn
	peak := b.held()
	for i := range n {
		conn, err := net.DialTimeout("tcp", base, 5*time.Second)
		if err != nil {
			break
		}
		conn.(*net.TCPConn).SetReadBuffer(4096)
		fmt.Fprintf(conn, "GET /api/v1/cards/%s?n=%d HTTP/1.1\r\nHost: %s\r\nFly-Client-IP: %s\r\n\r\n", card, i, base, address(4_000_000+i))
		open = append(open, conn)
		peak = max(peak, b.held())
	}
	for range 20 {
		time.Sleep(100 * time.Millisecond)
		peak = max(peak, b.held())
	}
	began := time.Now()
	status, _, err := get("/api/v1/boards/DEMO", 5_000_000, "gzip")
	fmt.Printf("%d who don't take their answer: %.0f MB at most, running: %v, somebody else gets %d after %s ms %v\n", len(open), peak, b.alive(), status, ms(time.Since(began)), err)
	for _, conn := range open {
		conn.Close()
	}
}
