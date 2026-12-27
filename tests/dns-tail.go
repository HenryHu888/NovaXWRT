// Build with isolated-isp.go. Run only inside a namespace with lo alone.
// No payload capture. The synthetic relay accepts only the two fixture DoH IPs.
package main

import (
	"bytes"
	"encoding/base64"
	"encoding/binary"
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"os"
	"strings"
	"sync"
	"syscall"
	"time"
	"unsafe"
)

func init() {
	if len(os.Args) < 2 || !strings.HasPrefix(os.Args[1], "tail-") {
		return
	}
	ifs, err := net.Interfaces()
	if err != nil || len(ifs) != 1 || ifs[0].Flags&net.FlagLoopback == 0 {
		log.Fatal("requires loopback isolation")
	}
	switch os.Args[1] {
	case "tail-server":
		srv := http.Server{Addr: ":443", ReadHeaderTimeout: 4 * time.Second, ConnState: func(c net.Conn, s http.ConnState) {
			if s == http.StateNew {
				fmt.Println("open", time.Now().UnixMicro(), c.LocalAddr())
			}
		}}
		http.HandleFunc("/dns-query", timedDoH)
		http.HandleFunc("/generate_204", func(w http.ResponseWriter, r *http.Request) { w.WriteHeader(204) })
		log.Fatal(srv.ListenAndServeTLS("/tmp/test.crt", "/tmp/key.pem"))
	case "tail-relay":
		if os.Args[2] != "127.0.0.1:1070" && os.Args[2] != "198.51.100.1:1080" {
			log.Fatal("wrong listener")
		}
		ln, err := net.Listen("tcp4", os.Args[2])
		if err != nil {
			log.Fatal(err)
		}
		for {
			c, err := ln.Accept()
			if err != nil {
				log.Fatal(err)
			}
			go tailRelay(c.(*net.TCPConn), os.Args[3])
		}
	case "tail-client":
		tailClient(os.Args[2])
	default:
		log.Fatal("bad fixture command")
	}
	os.Exit(0)
}

func timedDoH(w http.ResponseWriter, r *http.Request) {
	start := time.Now()
	local := r.Context().Value(http.LocalAddrContextKey).(*net.TCPAddr).IP.String()
	var q []byte
	if r.Method == "GET" {
		q, _ = base64.RawURLEncoding.DecodeString(r.URL.Query().Get("dns"))
	} else {
		q, _ = io.ReadAll(io.LimitReader(r.Body, 4096))
		r.Body = io.NopCloser(bytes.NewReader(q))
	}
	if len(q) < 17 || int(q[12])+13 >= len(q) {
		http.Error(w, "bad fixture request", 400)
		return
	}
	label := strings.ToLower(string(q[13 : 13+int(q[12])]))
	defer func() {
		fmt.Println("up", start.UnixMicro(), time.Since(start).Microseconds(), local, r.ProtoMajor, label)
	}()
	secondary := local == "1.12.12.12" || local == "8.8.8.8"
	if label == "primary-offline" && local == "223.5.5.5" {
		fmt.Println("failed-primary", r.Host, r.TLS.ServerName)
		http.Error(w, "offline", 503)
		return
	}
	if strings.HasPrefix(label, "down-") || (secondary && strings.HasPrefix(label, "fail-")) {
		http.Error(w, "offline", 503)
		return
	}
	if strings.HasPrefix(label, "slow-") && secondary {
		time.Sleep(90 * time.Millisecond)
	}
	if strings.HasPrefix(label, "pending-") {
		time.Sleep(420 * time.Millisecond)
	}
	if strings.HasPrefix(label, "same-") || strings.HasPrefix(label, "frontsame-") || strings.HasPrefix(label, "mixed-") || strings.HasPrefix(label, "distinct-") || strings.HasPrefix(label, "rate-") {
		time.Sleep(8 * time.Millisecond)
	}
	doh(w, r)
}

func tailRelay(c *net.TCPConn, mode string) {
	defer c.Close()
	c.SetDeadline(time.Now().Add(60 * time.Second))
	var b [260]byte
	if _, err := io.ReadFull(c, b[:2]); err != nil || b[0] != 5 {
		return
	}
	if _, err := io.ReadFull(c, b[:b[1]]); err != nil {
		return
	}
	c.Write([]byte{5, 0})
	if _, err := io.ReadFull(c, b[:10]); err != nil || !bytes.Equal(b[:4], []byte{5, 1, 0, 1}) || binary.BigEndian.Uint16(b[8:]) != 443 {
		return
	}
	ip := net.IP(b[4:8]).String()
	if ip != "1.1.1.1" && ip != "8.8.8.8" {
		return
	}
	dialer := net.Dialer{Timeout: time.Second}
	if os.Getenv("NOVAX_SPLIT") != "" {
		dialer.LocalAddr = &net.TCPAddr{IP: net.IPv4(127, 0, 0, 2)}
	}
	target, err := dialer.Dial("tcp4", ip+":443")
	if err != nil {
		return
	}
	defer target.Close()
	u := target.(*net.TCPConn)
	if err = c.SetNoDelay(mode != "nagle" && mode != "downstream"); err != nil {
		log.Fatal(err)
	}
	if err = u.SetNoDelay(mode != "nagle" && mode != "upstream"); err != nil {
		log.Fatal(err)
	}
	c.Write([]byte{5, 0, 0, 1, 0, 0, 0, 0, 0, 0})
	pump := func(to, from *net.TCPConn, dir string) {
		defer to.CloseWrite()
		raw, _ := to.SyscallConn()
		buf := make([]byte, 8192)
		for {
			n, e := from.Read(buf)
			if e != nil {
				return
			}
			if _, e = to.Write(buf[:n]); e != nil {
				return
			}
			if os.Getenv("TRACE_QUEUE") == "1" {
				// Linux SIOCOUTQNSD only on our own two synthetic relay sockets.
				var unsent int32
				raw.Control(func(fd uintptr) {
					if _, _, errno := syscall.Syscall(syscall.SYS_IOCTL, fd, 0x894B, uintptr(unsafe.Pointer(&unsent))); errno != 0 {
						log.Fatal(errno)
					}
				})
				fmt.Println("write", time.Now().UnixMicro(), ip, dir, n, unsent)
			}
		}
	}
	go pump(u, c, "request")
	pump(c, u, "reply")
}

func tailClient(scope string) {
	bad := 0
	run := func(stage, label string, port, width, batches int, duplicate bool) {
		samples := make(chan string, width*batches)
		var wg sync.WaitGroup
		id := 0
		for batch := 0; batch < batches; batch++ {
			ready := make(chan struct{})
			var prepared sync.WaitGroup
			prepared.Add(width)
			for i := 0; i < width; i++ {
				id++
				k := id
				if duplicate {
					k = batch + 1
				}
				name := fmt.Sprintf("%s-%d", label, k)
				wg.Add(1)
				go func(id int) {
					defer wg.Done()
					client := 1 + (id-1)%4
					local := net.IPv4(127, 0, 0, byte(1+client))
					addr := fmt.Sprintf("127.0.0.1:%d", port)
					tcp := stage == "mixed" && id%2 == 0
					var c net.Conn
					var err error
					dial := time.Now()
					if tcp {
						c, err = (&net.Dialer{LocalAddr: &net.TCPAddr{IP: local}, Timeout: time.Second}).Dial("tcp4", addr)
					} else {
						c, err = (&net.Dialer{LocalAddr: &net.UDPAddr{IP: local}}).Dial("udp4", addr)
					}
					if err == nil {
						defer c.Close()
					}
					dialTime := time.Since(dial)
					q := []byte{byte(id >> 8), byte(id), 1, 0, 0, 1, 0, 0, 0, 0, 0, 0}
					suffix := ".audit.example.org"
					last := byte(1)
					if strings.HasPrefix(label, "cn-") || (label == "split" && id%2 == 0) {
						suffix = ".aliyun.com"
						if scope == "split" {
							last = 2
						}
					}
					if label == "expiry" {
						suffix = ".example.org"
					}
					for _, s := range strings.Split(name+suffix, ".") {
						q = append(q, byte(len(s)))
						q = append(q, s...)
					}
					q = append(q, 0, 0, 1, 0, 1)
					var ans [4096]byte
					prepared.Done()
					<-ready
					start := time.Now()
					if err != nil {
						status := "dial-error"
						if e, ok := err.(net.Error); ok && e.Timeout() {
							status = "timeout"
						}
						samples <- fmt.Sprintln("q", stage, port, id, client, name, dial.UnixMicro(), dialTime.Microseconds(), status)
						return
					}
					frame := q
					if tcp {
						frame = append(binary.BigEndian.AppendUint16(nil, uint16(len(q))), q...)
					}
					if err = c.SetDeadline(start.Add(6 * time.Second)); err == nil {
						_, err = c.Write(frame)
					}
					var n int
					if err == nil && tcp {
						_, err = io.ReadFull(c, ans[:2])
						if err == nil {
							n = int(binary.BigEndian.Uint16(ans[:]))
							if n > len(ans) {
								err = io.ErrShortBuffer
							} else {
								n, err = io.ReadFull(c, ans[:n])
							}
						}
					} else if err == nil {
						n, err = c.Read(ans[:])
					}
					us := time.Since(start).Microseconds()
					status := "invalid"
					if err != nil {
						status = "io-error"
						if e, ok := err.(net.Error); ok && e.Timeout() {
							status = "timeout"
						}
					} else if n >= len(q) && bytes.Equal(q[:2], ans[:2]) && ans[2]&0x80 != 0 && bytes.Equal(q[12:], ans[12:len(q)]) {
						if ans[3]&15 == 5 {
							status = "refused"
						} else if ans[3]&15 == 2 {
							status = "servfail"
						} else if ans[3]&15 == 0 && ans[7] == 1 && n >= len(q)+16 && bytes.Equal(ans[n-4:n], []byte{11, 0, 0, last}) {
							status = "ok"
						}
					}
					samples <- fmt.Sprintln("q", stage, port, id, client, name, start.UnixMicro(), us, status)
				}(id)
			}
			prepared.Wait()
			close(ready)
			if stage == "sustained" || stage == "pending" {
				time.Sleep(5 * time.Millisecond)
			} else {
				wg.Wait()
			}
		}
		wg.Wait()
		close(samples)
		for s := range samples {
			fmt.Print(s)
			expected := " ok\n"
			if stage == "down" {
				expected = " servfail\n"
			}
			if !strings.HasSuffix(s, expected) {
				bad++
			}
		}
	}
	if scope == "pending" {
		// Keep more than the stock 150 slots busy without one large UDP burst.
		run("pending", "pending", 53, 8, 48, false)
		run("after", "after", 53, 8, 8, false)
		if bad > 0 {
			log.Fatalf("bad replies %d", bad)
		}
		return
	}
	if scope == "split" || scope == "baseline" {
		run("cn-cold", "cn-cold", 53, 1, 128, false)
		run("cn-hot", "cn-cold", 53, 1, 128, false)
		run("proxy-cold", "proxy-cold", 53, 1, 128, false)
		run("proxy-hot", "proxy-cold", 53, 1, 128, false)
		run("cn-burst", "cn-burst", 53, 16, 16, false)
		run("proxy-burst", "proxy-burst", 53, 16, 16, false)
		run("split", "split", 53, 16, 32, false)
		run("same", "same", 5335, 16, 16, true)
		if bad > 0 {
			log.Fatalf("bad replies %d", bad)
		}
		return
	}
	run("connect", "connect", 53, 1, 1, false)
	time.Sleep(120 * time.Millisecond)
	run("cold", "cold", 53, 1, 192, false)
	run("hot", "cold", 53, 1, 192, false)
	run("backend", "backend", 5335, 1, 192, false)
	if scope == "diag" || scope == "china" {
		run("china", "china", 15353, 1, 128, false)
	}
	if scope != "diag" && scope != "brief" {
		run("burst", "distinct", 53, 16, 16, false)
		run("same", "same", 5335, 16, 20, true)
		run("frontsame", "frontsame", 53, 16, 20, true)
		run("mixed", "mixed", 53, 8, 24, true)
		run("sustained", "rate", 53, 4, 120, false)
		run("slow", "slow", 53, 4, 24, false)
		time.Sleep(180 * time.Millisecond)
		run("fail", "fail", 53, 4, 24, false)
		run("down", "down", 53, 4, 4, false)
		run("recover", "recover", 53, 4, 12, false)
		run("prime", "expiry", 53, 1, 12, false)
		time.Sleep(5300 * time.Millisecond)
		run("expired", "expiry", 53, 1, 12, false)
		time.Sleep(250 * time.Millisecond)
		run("refilled", "expiry", 53, 1, 12, false)
	}
	time.Sleep(200 * time.Millisecond)
	if bad > 0 {
		log.Fatalf("bad replies %d", bad)
	}
}
