// Build alongside isolated-isp.go. Run only on an isolated loopback fixture.
package main

import (
	"context"
	"crypto/tls"
	"fmt"
	"log"
	"net"
	"net/http"
	"os"
	"sort"
	"strings"
	"sync"
	"time"
)

func init() {
	if len(os.Args) != 2 || (os.Args[1] != "burst-server" && os.Args[1] != "burst-client") {
		return
	}
	ifs, err := net.Interfaces()
	if err != nil || len(ifs) != 1 || ifs[0].Flags&net.FlagLoopback == 0 {
		log.Fatal("require isolated loopback")
	}
	if os.Args[1] == "burst-server" {
		mode := os.Getenv("BURST_MODE")
		h := http.NewServeMux()
		h.HandleFunc("/dns-query", func(w http.ResponseWriter, r *http.Request) {
			// Deterministic service time, with a slower secondary. Count both.
			addr := r.Context().Value(http.LocalAddrContextKey).(*net.TCPAddr).IP.String()
			fmt.Println("protocol", r.ProtoMajor)
			if mode == "fail" && (addr == "223.5.5.5" || addr == "1.1.1.1") {
				fmt.Println("unavailable")
				http.Error(w, "offline", http.StatusServiceUnavailable)
				return
			}
			if addr == "1.12.12.12" || addr == "8.8.8.8" {
				time.Sleep(20 * time.Millisecond)
			} else {
				time.Sleep(7 * time.Millisecond)
			}
			doh(w, r)
		})
		server := http.Server{Addr: ":443", Handler: h, ReadHeaderTimeout: 4 * time.Second, ConnState: func(_ net.Conn, s http.ConnState) {
			if s == http.StateNew {
				fmt.Println("accepted")
			}
		}}
		// Simulate a transient route outage that affects the first two
		// handshakes per endpoint. Later connections succeed immediately.
		if mode == "stall" || mode == "stall-long" {
			var mu sync.Mutex
			n := map[string]int{}
			server.TLSConfig = &tls.Config{GetConfigForClient: func(hi *tls.ClientHelloInfo) (*tls.Config, error) {
				addr := hi.Conn.LocalAddr().String()
				mu.Lock()
				n[addr]++
				initial := n[addr] <= 2
				mu.Unlock()
				if initial {
					fmt.Println("stalled")
					if mode == "stall-long" {
						time.Sleep(3700 * time.Millisecond)
					} else {
						time.Sleep(1500 * time.Millisecond)
					}
				}
				return nil, nil
			}}
		}
		if mode == "h1" {
			server.Protocols = new(http.Protocols)
			server.Protocols.SetHTTP1(true)
		}
		log.Fatal(server.ListenAndServeTLS("/tmp/test.crt", "/tmp/key.pem"))
	}
	query := func(scope, label string, width, batches, repeat int, same bool) {
		var times []int64
		for x := 0; x < repeat; x++ {
			for b := 0; b < batches; b++ {
				var ready sync.WaitGroup
				ready.Add(width)
				start := make(chan struct{})
				results := make(chan int64, width)
				for i := 0; i < width; i++ {
					k := b*width + i
					if same {
						k = b
					}
					name := fmt.Sprintf("%s-%d.audit.example.org.", scope, k)
					go func() {
						// Each client needs its own resolver. Go otherwise combines duplicates.
						rr := net.Resolver{PreferGo: true, Dial: func(c context.Context, n, _ string) (net.Conn, error) {
							return (&net.Dialer{Timeout: time.Second}).DialContext(c, n, "10.77.0.1:53")
						}}
						ready.Done()
						<-start
						wait := 3 * time.Second
						if os.Getenv("BURST_MODE") == "stall-long" {
							wait = 5 * time.Second
						}
						c, cancel := context.WithTimeout(context.Background(), wait)
						defer cancel()
						t := time.Now()
						ans, err := rr.LookupIP(c, "ip4", name)
						if err != nil || len(ans) != 1 || ans[0].String() != "11.0.0.1" {
							log.Fatal("bad answer ", label, err)
						}
						results <- time.Since(t).Microseconds()
					}()
				}
				ready.Wait()
				close(start)
				for range width {
					times = append(times, <-results)
				}
			}
		}
		sort.Slice(times, func(i, j int) bool { return times[i] < times[j] })
		n := len(times)
		fmt.Printf("%s n=%d p50_us=%d p95_us=%d max_us=%d\n", label, n, times[(n-1)/2], times[(95*n-1)/100], times[n-1])
		time.Sleep(100 * time.Millisecond)
		raw, err := os.ReadFile("/tmp/isp.log")
		if err != nil {
			log.Fatal(err)
		}
		s := string(raw)
		if strings.HasPrefix(os.Getenv("BURST_MODE"), "stall") && strings.Count(s, "stalled\n") != 4 {
			log.Fatal("stall fixture not exercised")
		}
		fmt.Printf("cumulative accepted=%d direct=%d proxy=%d h2=%d h1=%d\n", strings.Count(s, "accepted\n"), strings.Count(s, "audit-direct\n"), strings.Count(s, "audit-proxy\n"), strings.Count(s, "protocol 2\n"), strings.Count(s, "protocol 1\n"))
	}
	query("first", "first", 24, 1, 1, false)
	query("parallel", "new", 24, 3, 1, false)
	query("parallel", "hits", 24, 3, 4, false)
	query("shared", "shared", 24, 4, 1, true)
	os.Exit(0)
}
