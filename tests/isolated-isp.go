// Fixture for a network namespace inside the disposable x86 test VM.
// The guest has two unconnected QEMU hubs and no host, bridge or SLIRP interface.
package main

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/binary"
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"os"
	"sort"
	"strings"
	"time"
)

var hot bool

func doh(w http.ResponseWriter, r *http.Request) {
	local := r.Context().Value(http.LocalAddrContextKey).(*net.TCPAddr).IP.String()
	peer, _, _ := net.SplitHostPort(r.RemoteAddr)
	direct := local == "223.5.5.5" || local == "1.12.12.12"
	// The ISP proxy connects from its own loopback address, not the WAN.
	// Use a real origin check even when both sets of resolvers would answer.
	if os.Getenv("NOVAX_SPLIT") != "" {
		// Only the lab relay binds this source. Both paths use loopback.
		if direct == (peer == "127.0.0.2") {
			fmt.Println("unproxied", local, peer)
			http.Error(w, "wrong origin", http.StatusForbidden)
			return
		}
	} else if !direct && peer != local {
		fmt.Println("unproxied")
		http.Error(w, "wrong origin", http.StatusForbidden)
		return
	}
	if _, err := os.Stat("/tmp/doh-online"); !direct && err != nil {
		fmt.Println("offline-doh")
		http.Error(w, "offline", http.StatusServiceUnavailable)
		return
	}
	var q []byte
	if r.Method == "GET" {
		q, _ = base64.RawURLEncoding.DecodeString(r.URL.Query().Get("dns"))
	} else {
		q, _ = io.ReadAll(io.LimitReader(r.Body, 4096))
	}
	// Both families resolve only to the fixture inside the isolated hub.
	if len(q) < 17 || binary.BigEndian.Uint16(q[4:6]) != 1 {
		http.Error(w, "missing question", http.StatusBadRequest)
		return
	}
	i := 12
	var labels []string
	for i < len(q) && q[i] > 0 && q[i] <= 63 {
		if i+1+int(q[i]) >= len(q) {
			http.Error(w, "bad label", http.StatusBadRequest)
			return
		}
		labels = append(labels, string(q[i+1:i+1+int(q[i])]))
		i += 1 + int(q[i])
	}
	if i+5 > len(q) || q[i] != 0 {
		http.Error(w, "invalid question", http.StatusBadRequest)
		return
	}
	host := strings.ToLower(strings.Join(labels, "."))
	fmt.Println("answer", host, local, binary.BigEndian.Uint16(q[i+1:]))
	if strings.HasSuffix(host, ".audit.example.org") {
		if direct {
			fmt.Println("audit-direct")
		} else {
			fmt.Println("audit-proxy")
		}
	}
	d := append([]byte{}, q[:i+5]...)
	d[2], d[3] = 0x81, 0x80
	clear(d[6:12])
	switch binary.BigEndian.Uint16(q[i+1:]) {
	case 1:
		if host == "absent.audit.example.org" {
			// NXDOMAIN. The SOA minimum (300) precedes the HTTP age (250).
			zone := 13 + q[12]
			d[3], d[9] = 0x83, 1
			d = append(d, 0xc0, zone, 0, 6, 0, 1)
			d = binary.BigEndian.AppendUint32(d, 600)
			d = append(d, 0, 24, 0xc0, zone, 0xc0, zone)
			for _, n := range []uint32{1, 60, 60, 3600, 300} {
				d = binary.BigEndian.AppendUint32(d, n)
			}
			w.Header().Set("Age", "250")
			break
		}
		if host == "wide.wikimedia.org" {
			// Exceed the advertised UDP payload to exercise TCP fallback.
			d[7] = 160
			for n := 1; n <= 160; n++ {
				d = append(d, 0xc0, 0x0c, 0, 1, 0, 1, 0, 0, 0, 60, 0, 4, 11, 0, 4, byte(n))
			}
			break
		}
		d[7] = 1
		var ttl uint32 = 5
		last := byte(1)
		if direct && hot && (host == "connect.rom.miui.com" || host == "cp.cloudflare.com") {
			ttl, last = 300, 2
		}
		if strings.HasSuffix(host, ".audit.example.org") {
			ttl = 120
		}
		if host == "aged.audit.example.org" {
			ttl = 600
			w.Header().Set("Age", "250")
		}
		// Different test answers make cross-policy cache reuse visible.
		if direct && (strings.HasSuffix(host, ".probe.audit.example.org") || os.Getenv("NOVAX_SPLIT") != "") {
			last = 2
		}
		if host == "alias.aliyun.com" || host == "alias.audit.example.org" {
			// The final A record belongs to a name from the opposite list.
			alias := "www.google.com"
			if host == "alias.audit.example.org" {
				alias = "www.aliyun.com"
			}
			d[7] = 2
			d = append(d, 0xc0, 0x0c, 0, 5, 0, 1, 0, 0, 0, 60, 0, byte(len(alias)+2))
			offset := len(d)
			for _, part := range strings.Split(alias, ".") {
				d = append(d, byte(len(part)))
				d = append(d, part...)
			}
			d = append(d, 0, 0xc0, byte(offset))
		} else {
			d = append(d, 0xc0, 0x0c)
		}
		d = append(d, 0, 1, 0, 1)
		d = binary.BigEndian.AppendUint32(d, ttl)
		if strings.HasSuffix(host, "-flow.audit.example.org") {
			d = append(d, 0, 4, 11, 0, 9, 9)
		} else {
			d = append(d, 0, 4, 11, 0, 0, last)
		}
	case 28:
		// 3fff::/20 is reserved for examples. The locked dnsmasq
		// intentionally rejects the older 2001:db8::/32 at its rebind gate.
		d[7] = 1
		d = append(d, 0xc0, 0x0c, 0, 28, 0, 1, 0, 0, 0, 30, 0, 16,
			0x3f, 0xff, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1)
		if host == "dual.probe.audit.example.org" {
			binary.BigEndian.PutUint32(d[len(d)-22:], 2)
		}
	}
	w.Header().Set("Content-Type", "application/dns-message")
	w.Write(d)
	if direct {
		fmt.Println("direct-doh")
	} else if r.Header.Get("X-Lab-Check") == "recover" {
		fmt.Println("probe-doh")
	} else {
		fmt.Println("doh")
	}
}

// Only the synthetic LAN client calls this. Reuse a Go process, certificate
// pool and UDP resolver. Each HTTPS sample opens a new TCP+TLS connection.
func bench(gw, mode string) {
	ip := net.ParseIP(gw)
	if ip == nil || !ip.IsPrivate() || (mode != "direct" && mode != "proxy") {
		log.Fatal("invalid lab client")
	}
	r := &net.Resolver{PreferGo: true, Dial: func(ctx context.Context, network, _ string) (net.Conn, error) {
		return (&net.Dialer{Timeout: 4 * time.Second}).DialContext(ctx, network, net.JoinHostPort(gw, "53"))
	}}
	d := &net.Dialer{Resolver: r, Timeout: 6 * time.Second}
	client := &http.Client{Timeout: 9 * time.Second, Transport: &http.Transport{
		DisableKeepAlives: true,
		DialContext:       func(ctx context.Context, _, addr string) (net.Conn, error) { return d.DialContext(ctx, "tcp4", addr) },
	}}
	for _, what := range []string{"dns", "https"} {
		run := func(host string) int64 {
			t := time.Now()
			if what == "dns" {
				a, err := r.LookupIP(context.Background(), "ip4", host+".")
				if err != nil || len(a) != 1 || a[0].String() != "11.0.0.1" {
					log.Fatal("unexpected DNS")
				}
			} else {
				res, err := client.Get("https://" + host + "/generate_204")
				if err != nil || res.StatusCode != 204 {
					log.Fatal("unexpected HTTPS")
				}
				res.Body.Close()
			}
			return time.Since(t).Microseconds()
		}
		prefix := mode + "-" + what + "-"
		run(prefix + "init.audit.example.org")
		for _, kind := range []string{"cold", "warm"} {
			var times []int64
			for i := 0; i < 32; i++ {
				times = append(times, run(fmt.Sprintf("%s%d.audit.example.org", prefix, i)))
			}
			sort.Slice(times, func(i, j int) bool { return times[i] < times[j] })
			// Nearest-rank P50/P95; only numeric timing data leave the guest.
			fmt.Printf("bench-%s-%s-%s-n32-us-p50-%d-p95-%d\n", mode, what, kind, times[15], times[30])
		}
	}
}

// In the isolated client namespace, measure the complete path including
// routing, NAT, origin TLS validation, and an actual response body.
func flow(gw, mode string) {
	ip := net.ParseIP(gw)
	if ip == nil || !ip.IsPrivate() || (mode != "direct" && mode != "proxy") {
		log.Fatal("invalid lab client")
	}
	r := &net.Resolver{PreferGo: true, Dial: func(ctx context.Context, network, _ string) (net.Conn, error) {
		return (&net.Dialer{Timeout: 4 * time.Second}).DialContext(ctx, network, net.JoinHostPort(gw, "53"))
	}}
	d := &net.Dialer{Resolver: r, Timeout: 5 * time.Second}
	tr := &http.Transport{DisableCompression: true, DialContext: func(ctx context.Context, _, addr string) (net.Conn, error) {
		return d.DialContext(ctx, "tcp4", addr)
	}}
	client := &http.Client{Timeout: 15 * time.Second, Transport: tr}
	defer tr.CloseIdleConnections()
	for _, kind := range []string{"cold", "hot", "greeting", "https", "reuse", "download", "upload"} {
		var samples []int64
		count := 32
		if kind == "download" || kind == "upload" {
			count = 12
		} else if kind == "cold" || kind == "hot" {
			count = 128
		}
		for i := 0; i <= count; i++ {
			// "https" always has a new name, TCP and TLS connection.
			url := "https://" + mode + "-flow.audit.example.org/"
			if kind == "https" {
				url = fmt.Sprintf("https://%s-%d-flow.audit.example.org/", mode, i)
			}
			start := time.Now()
			switch kind {
			case "cold", "hot":
				host := fmt.Sprintf("%s-%d-meter.audit.example.org.", mode, i)
				ips, err := r.LookupIP(context.Background(), "ip4", host)
				if err != nil || len(ips) != 1 || ips[0].String() != "11.0.0.1" {
					log.Fatal("wrong DNS result")
				}
			case "greeting":
				c, err := d.Dial("tcp4", "11.0.9.9:32161")
				if err != nil {
					log.Fatal(err)
				}
				c.SetDeadline(time.Now().Add(4 * time.Second))
				var b [3]byte
				if _, err := io.ReadFull(c, b[:]); err != nil || string(b[:]) != "OK\n" {
					log.Fatal("missing greeting")
				}
				c.Close()
			default:
				var res *http.Response
				var err error
				if kind == "upload" {
					res, err = client.Post(url+"flow", "application/octet-stream", bytes.NewReader(flowBlock))
				} else if kind == "download" {
					res, err = client.Get(url + "flow")
				} else {
					res, err = client.Get(url + "generate_204")
				}
				if err != nil {
					log.Fatal(err)
				}
				n, err := io.Copy(io.Discard, res.Body)
				res.Body.Close()
				if err != nil || (kind == "download" && (n != int64(len(flowBlock)) || res.StatusCode != 200)) ||
					(kind != "download" && res.StatusCode != 204) {
					log.Fatal("bad transfer")
				}
			}
			if i > 0 {
				samples = append(samples, time.Since(start).Microseconds())
			}
		}
		for i, v := range samples {
			if i%12 == 0 {
				fmt.Printf("raw-%s-%s-us", mode, kind)
			}
			fmt.Printf("-%d", v)
			if i%12 == 11 || i+1 == count {
				fmt.Println()
			}
		}
		sort.Slice(samples, func(i, j int) bool { return samples[i] < samples[j] })
		fmt.Printf("flow-%s-%s-n%d-us-p50-%d-p95-%d-p99-%d\n", mode, kind, count, samples[(count-1)/2], samples[(count*95+99)/100-1], samples[(count*99+99)/100-1])
	}
}

var flowBlock = make([]byte, 256*1024)

func origin() {
	l, err := net.Listen("tcp4", "11.0.9.9:32161")
	if err != nil {
		log.Fatal(err)
	}
	go func() {
		for {
			c, err := l.Accept()
			if err != nil {
				return
			}
			c.SetWriteDeadline(time.Now().Add(3 * time.Second))
			io.WriteString(c, "OK\n")
			c.Close()
		}
	}()
	http.HandleFunc("/flow", func(w http.ResponseWriter, r *http.Request) {
		if r.Method == "POST" {
			n, err := io.Copy(io.Discard, io.LimitReader(r.Body, int64(len(flowBlock)+1)))
			if err != nil || n != int64(len(flowBlock)) {
				http.Error(w, "bad size", 400)
				return
			}
			w.WriteHeader(204)
			return
		}
		w.Write(flowBlock)
	})
}

func main() {
	if len(os.Args) == 4 && os.Args[1] == "flow" {
		flow(os.Args[2], os.Args[3])
		return
	}
	if len(os.Args) == 2 && os.Args[1] == "flow-origin" {
		origin()
	}
	if len(os.Args) == 4 && os.Args[1] == "bench" {
		bench(os.Args[2], os.Args[3])
		return
	}
	scenario, err := os.ReadFile("/tmp/scenario")
	if err != nil {
		log.Fatal(err)
	}
	hot = strings.TrimSpace(string(scenario)) == "hot"
	http.HandleFunc("/dns-query", doh)
	http.HandleFunc("/generate_204", func(w http.ResponseWriter, r *http.Request) { w.WriteHeader(204) })
	http.HandleFunc("/bad", func(w http.ResponseWriter, r *http.Request) { fmt.Fprintln(w, "invalid") })
	http.HandleFunc("/good1099", func(w http.ResponseWriter, r *http.Request) {
		fmt.Fprintln(w, "socks://198.51.100.1:1099#Test")
	})
	http.HandleFunc("/subscribe/", func(w http.ResponseWriter, r *http.Request) {
		if r.URL.EscapedPath() != "/subscribe/%E6%B5%8B%E8%AF%95" ||
			r.URL.RawQuery != "source=tests&format=clash&name=a%2Bb%2Fc%3D%26demo&flag=1" {
			http.Error(w, "missing fixture query", http.StatusBadRequest)
			return
		}
		fmt.Println("subscription-path-query")
		fmt.Fprintln(w, "socks://198.51.100.1:1080#Test")
	})
	s := &http.Server{Addr: ":443", ReadHeaderTimeout: 4 * time.Second}
	log.Fatal(s.ListenAndServeTLS("/tmp/test.crt", "/tmp/key.pem"))
}
