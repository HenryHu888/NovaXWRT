// SPDX-License-Identifier: GPL-3.0-or-later
// Build within the patched MosDNS module. Runs a real resolver process with
// two isolated UDP upstreams. No client requests leave the loopback device.
package main

import (
	"encoding/json"
	"fmt"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"slices"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"syscall"
	"time"

	"github.com/miekg/dns"
)

const clients = 8

func must(err error) {
	if err != nil {
		panic(err)
	}
}

type upstream struct {
	addr   string
	count  atomic.Int64
	unique atomic.Int64
	seen   sync.Map
}

func ip(route, j int, v6 bool) net.IP {
	if v6 {
		return net.ParseIP(fmt.Sprintf("2001:db8:%x::%x", route+1, j+1))
	}
	return net.IPv4(192, 0, byte(2+route), byte(j+1)).To4()
}

func (u *upstream) listen(route int) {
	conn, err := net.ListenPacket("udp4", "127.0.0.1:0")
	must(err)
	u.addr = conn.LocalAddr().String()
	s := &dns.Server{PacketConn: conn, Handler: dns.HandlerFunc(func(w dns.ResponseWriter, q *dns.Msg) {
		u.count.Add(1)
		if _, loaded := u.seen.LoadOrStore(q.Question[0], struct{}{}); !loaded {
			u.unique.Add(1)
		}
		name := q.Question[0].Name
		m := new(dns.Msg).SetReply(q)
		m.Compress = true
		m.RecursionAvailable = true
		count := 1
		if strings.HasPrefix(name, "c") {
			count = 4
			m.Answer = append(m.Answer, &dns.CNAME{Hdr: dns.RR_Header{Name: name, Rrtype: dns.TypeCNAME, Class: dns.ClassINET, Ttl: 3600}, Target: "fixture.example."})
			name = "fixture.example."
		}
		for j := 0; j < count; j++ {
			h := dns.RR_Header{Name: name, Rrtype: q.Question[0].Qtype, Class: dns.ClassINET, Ttl: 3600}
			if h.Rrtype == dns.TypeA {
				m.Answer = append(m.Answer, &dns.A{Hdr: h, A: ip(route, j, false)})
			} else {
				m.Answer = append(m.Answer, &dns.AAAA{Hdr: h, AAAA: ip(route, j, true)})
			}
		}
		must(w.WriteMsg(m))
	})}
	go func() { must(s.ActivateAndServe()) }()
}

func config(rules, addr string, up *[2]upstream, perRoute int) string {
	out := "log:\n  level: error\nplugins:\n"
	for i, name := range []string{"chnlist", "gfwlist"} {
		out += fmt.Sprintf(`  - tag: %s
    type: domain_set
    args:
      files: [%q]
  - tag: cache%d
    type: cache
    args:
      size: %d
      lazy_cache_ttl: 86400
      coalesce_misses: true
      prefetch: true
      prefetch_min_hits: 8
      prefetch_before_expire: 10
      prefetch_on_hit: true
  - tag: forward%d
    type: forward
    args:
      upstreams:
        - addr: "udp://%s"
  - tag: route%d
    type: sequence
    args:
      - exec: $cache%d
      - matches: "!has_resp"
        exec: $forward%d
`, name, filepath.Join(rules, name), i, perRoute, i, up[i].addr, i, i, i)
	}
	out += `  - tag: main
    type: sequence
    args:
      - matches: qname $chnlist
        exec: goto route0
      - matches: qname $gfwlist
        exec: goto route1
      - exec: goto route1
`
	for _, network := range []string{"udp", "tcp"} {
		out += fmt.Sprintf(`  - tag: %s
    type: %s_server
    args:
      entry: main
      listen: %q
`, network, network, addr)
	}
	return out
}

type fixture struct {
	q     *dns.Msg
	count int
	first net.IP
}

func queries(rules string, keys int) []fixture {
	b, err := os.ReadFile(filepath.Join(rules, "chnlist"))
	must(err)
	names := strings.Fields(string(b))
	if len(names) < 4096 {
		panic("use the packaged chnlist and gfwlist")
	}
	qs := make([]fixture, keys)
	for i := range qs {
		route := i % 2
		suffix := names[(i/2)%len(names)]
		if route == 1 {
			suffix = "cache-fixture.invalid"
		}
		prefix := "a"
		count := 1
		if i&2 != 0 {
			prefix = "c"
			count = 5
		}
		qt := uint16(dns.TypeA)
		if i&4 != 0 {
			qt = dns.TypeAAAA
		}
		q := new(dns.Msg).SetQuestion(fmt.Sprintf("%s%d.%s.", prefix, i, suffix), qt)
		if i&8 != 0 {
			q.SetEdns0(1232, false)
		}
		qs[i] = fixture{q, count, ip(route, 0, qt == dns.TypeAAAA)}
	}
	return qs
}

type metrics struct {
	Queries             int
	Millis              int64
	QPS                 int
	CPUms               int64
	AnonKiB             int
	Forwards            int64
	P50us, P95us, P99us int64
	FileKiB             int
}

func fileKiB(pid int) int {
	b, err := os.ReadFile(fmt.Sprintf("/proc/%d/status", pid))
	must(err)
	v, err := strconv.Atoi(strings.Fields(strings.SplitN(string(b), "RssFile:", 2)[1])[0])
	must(err)
	return v
}

func info(pid int) (int64, int) {
	root := fmt.Sprintf("/proc/%d/", pid)
	b, err := os.ReadFile(root + "stat")
	must(err)
	fields := strings.Fields(strings.SplitN(string(b), ") ", 2)[1])
	u, err := strconv.ParseInt(fields[11], 10, 64)
	must(err)
	s, err := strconv.ParseInt(fields[12], 10, 64)
	must(err)
	hz, err := strconv.ParseInt(os.Getenv("CLK_TCK"), 10, 64)
	must(err)
	b, err = os.ReadFile(root + "status")
	must(err)
	anon, err := strconv.Atoi(strings.Fields(strings.SplitN(string(b), "RssAnon:", 2)[1])[0])
	must(err)
	return 1000 * (u + s) / hz, anon
}

func bench(pid int, addr string, upstreams *[2]upstream, qs []fixture, rounds int, network string) metrics {
	forwards := func() int64 { return upstreams[0].count.Load() + upstreams[1].count.Load() }
	before := forwards()
	rtts := make([]time.Duration, len(qs)*rounds)
	cpu, _ := info(pid)
	started := time.Now()
	var wg sync.WaitGroup
	failures := make(chan error, clients)
	for id := 0; id < clients; id++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			c := dns.Client{Net: network, Timeout: 4 * time.Second}
			conn, err := c.Dial(addr)
			if err != nil {
				failures <- err
				return
			}
			defer conn.Close()
			for i := id; i < rounds*len(qs); i += clients {
				f := qs[(i*1619)%len(qs)]
				q := *f.q
				q.Id = uint16(i + 7)
				a, elapsed, err := c.ExchangeWithConn(&q, conn)
				rtts[i] = elapsed
				if err != nil {
					failures <- err
					return
				}
				if a.Id != q.Id || a.Rcode != 0 || len(a.Question) != 1 || a.Question[0] != q.Question[0] || len(a.Answer) != f.count || a.Truncated {
					failures <- fmt.Errorf("mismatch at %d: %v", i, a)
					return
				}
				if f.count > 1 && a.Answer[0].(*dns.CNAME).Target != "fixture.example." {
					failures <- fmt.Errorf("alias mismatch")
					return
				}
				rr := a.Answer[0]
				if f.count > 1 {
					rr = a.Answer[1]
				}
				var got net.IP
				switch v := rr.(type) {
				case *dns.A:
					got = v.A
				case *dns.AAAA:
					got = v.AAAA
				}
				if !got.Equal(f.first) || rr.Header().Ttl < 3500 || rr.Header().Ttl > 3600 {
					failures <- fmt.Errorf("bad route or ttl at %d: %v", i, a)
					return
				}
			}
		}()
	}
	wg.Wait()
	close(failures)
	for err := range failures {
		must(err)
	}
	elapsed := time.Since(started)
	after, anon := info(pid)
	n := len(qs) * rounds
	slices.Sort(rtts)
	return metrics{n, elapsed.Milliseconds(), int(float64(n) / elapsed.Seconds()), after - cpu, anon, forwards() - before,
		rtts[(n-1)/2].Microseconds(), rtts[(n*95-1)/100].Microseconds(), rtts[(n*99-1)/100].Microseconds(), fileKiB(pid)}
}

func main() {
	if len(os.Args) != 3 {
		panic("dns BINARY PACKAGED_RULES_DIR")
	}
	runtime.GOMAXPROCS(8)
	if os.Getenv("CLK_TCK") == "" {
		out, err := exec.Command("getconf", "CLK_TCK").Output()
		must(err)
		must(os.Setenv("CLK_TCK", strings.TrimSpace(string(out))))
	}
	rules, err := filepath.Abs(os.Args[2])
	must(err)
	bin, err := exec.LookPath(os.Args[1])
	must(err)
	bin, err = filepath.Abs(bin)
	must(err)
	// Keep the short warm-cache fixture for historical comparisons.
	// Full runs must occupy both route caches with actual DNS keys.
	keys, perRoute := 8192, 16384
	switch os.Getenv("XWRT_DNS_FULL") {
	case "":
	case "32768":
		keys = 32768
	case "131072":
		keys, perRoute = 131072, 65536
	default:
		panic("XWRT_DNS_FULL must be 32768 or 131072")
	}
	qs := queries(rules, keys)
	var u [2]upstream
	for i := range u {
		u[i].listen(i)
	}
	l, err := net.Listen("tcp4", "127.0.0.1:0")
	must(err)
	addr := l.Addr().String()
	dir, err := os.MkdirTemp("", "xwrt-dns-")
	must(err)
	defer os.RemoveAll(dir)
	must(os.WriteFile(filepath.Join(dir, "config.yaml"), []byte(config(rules, addr, &u, perRoute)), 0600))
	must(l.Close())
	cmd := exec.Command(bin, "start", "-c", "config.yaml")
	cmd.Dir = dir
	cmd.Env = append(os.Environ(), "GOMAXPROCS=4")
	cmd.Stdout = os.Stderr
	cmd.Stderr = os.Stderr
	start := time.Now()
	must(cmd.Start())
	defer func() { cmd.Process.Signal(syscall.SIGTERM); cmd.Wait() }()
	for {
		c, err := net.DialTimeout("tcp4", addr, time.Millisecond*50)
		if err == nil {
			c.Close()
			break
		}
		if time.Since(start) > 10*time.Second {
			panic("DNS failed to start")
		}
		time.Sleep(time.Millisecond)
	}
	results := map[string]any{"binary": filepath.Base(bin), "start_ms": time.Since(start).Milliseconds()}
	pid := cmd.Process.Pid
	_, anon := info(pid)
	results["initial_KiB"] = anon
	results["initial_file_KiB"] = fileKiB(pid)
	udpRounds, tcpRounds := 12, 4
	if keys == 2*perRoute {
		udpRounds, tcpRounds = 4, 2
	}
	if os.Getenv("XWRT_DNS_SHORT") == "1" {
		udpRounds, tcpRounds = 2, 2
	}
	for _, phase := range []struct {
		name, network string
		rounds        int
	}{{"cold", "udp", 1}, {"udp", "udp", udpRounds}, {"tcp", "tcp", tcpRounds}} {
		result := bench(pid, addr, &u, qs, phase.rounds, phase.network)
		results[phase.name] = result
		// The upstream may retry a lost UDP reply. Count retries in Forwards
		// but require exactly half the distinct cold keys on each route.
		if phase.name == "cold" {
			results["distinct"] = [2]int64{u[0].unique.Load(), u[1].unique.Load()}
		}
		if u[0].unique.Load() != int64(keys/2) || u[1].unique.Load() != int64(keys/2) || (phase.name != "cold" && result.Forwards != 0) {
			panic(fmt.Sprintf("unexpected forwarding count: %v", results))
		}
	}
	must(json.NewEncoder(os.Stdout).Encode(results))
}
