// Fixture for a network namespace inside the disposable x86 test VM.
// The guest has two unconnected QEMU hubs and no host, bridge or SLIRP interface.
package main

import (
	"encoding/base64"
	"encoding/binary"
	"fmt"
	"io"
	"log"
	"net/http"
	"os"
	"time"
)

func doh(w http.ResponseWriter, r *http.Request) {
	if _, err := os.Stat("/tmp/doh-online"); err != nil {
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
	for i < len(q) && q[i] > 0 && q[i] <= 63 {
		i += 1 + int(q[i])
	}
	if i+5 > len(q) || q[i] != 0 {
		http.Error(w, "invalid question", http.StatusBadRequest)
		return
	}
	d := append([]byte{}, q[:i+5]...)
	d[2], d[3] = 0x81, 0x80
	clear(d[6:12])
	switch binary.BigEndian.Uint16(q[i+1:]) {
	case 1:
		d[7] = 1
		d = append(d, 0xc0, 0x0c, 0, 1, 0, 1, 0, 0, 0, 5, 0, 4, 11, 0, 0, 1)
	case 28:
		// 3fff::/20 is reserved for examples. The locked dnsmasq
		// intentionally rejects the older 2001:db8::/32 at its rebind gate.
		d[7] = 1
		d = append(d, 0xc0, 0x0c, 0, 28, 0, 1, 0, 0, 0, 30, 0, 16,
			0x3f, 0xff, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1)
	}
	w.Header().Set("Content-Type", "application/dns-message")
	w.Write(d)
	if r.Header.Get("X-Lab-Check") == "recover" {
		fmt.Println("probe-doh")
	} else {
		fmt.Println("doh")
	}
}

func main() {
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
