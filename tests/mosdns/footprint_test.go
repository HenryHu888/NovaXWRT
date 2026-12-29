// SPDX-License-Identifier: GPL-3.0-or-later
package cache

import (
	"fmt"
	"net"
	"runtime"
	"testing"
	"time"

	"github.com/miekg/dns"
)

// The same harness can be copied to the R2 tree without the compact tests.
// A wire round trip produces the same independent strings and IP slices as
// an actual upstream reply. Every fourth key uses the IPv6 view.
func footprintReply(name string, n int, typ uint16) *dns.Msg {
	q := new(dns.Msg).SetQuestion(name, typ)
	r := new(dns.Msg).SetReply(q)
	r.Compress = true
	if n > 1 {
		dest := "cdn." + name
		r.Answer = append(r.Answer, &dns.CNAME{Hdr: dns.RR_Header{Name: name, Class: dns.ClassINET, Rrtype: dns.TypeCNAME, Ttl: 900}, Target: dest})
		name = dest
	}
	for j := 0; j < n; j++ {
		h := dns.RR_Header{Name: name, Class: dns.ClassINET, Rrtype: typ, Ttl: uint32(7200 + j)}
		if typ == dns.TypeA {
			r.Answer = append(r.Answer, &dns.A{Hdr: h, A: net.IP{192, 0, 2, byte(j + 1)}})
		} else {
			ip := net.ParseIP("2001:db8::1")
			ip[15] = byte(j + 1)
			r.Answer = append(r.Answer, &dns.AAAA{Hdr: h, AAAA: ip})
		}
	}
	wire, err := r.Pack()
	if err != nil {
		panic(err)
	}
	out := new(dns.Msg)
	if err := out.Unpack(wire); err != nil {
		panic(err)
	}
	return out
}

func TestXWRTCacheFootprint(t *testing.T) {
	if testing.Short() {
		t.SkipNow()
	}
	const size = 16384
	var before, after runtime.MemStats
	runtime.GC()
	runtime.ReadMemStats(&before)
	caches := []*Cache{NewCache(&Args{Size: size, LazyCacheTTL: 86400}, Opts{}), NewCache(&Args{Size: size, LazyCacheTTL: 86400}, Opts{})}
	for route, c := range caches {
		defer c.Close()
		// Balance only the key distribution. Don't let randomized shard
		// occupancy change the number of records across A/B runs.
		slots := [64]int{}
		for i, n := 0, 0; n < size; i++ {
			name := fmt.Sprintf("host-%d-%06d.example.org.", route, i)
			typ := uint16(dns.TypeA)
			native := n%4 == 3
			if native {
				typ = dns.TypeAAAA
			}
			k := scopedKey(new(dns.Msg).SetQuestion(name, typ), native)
			shard := key(k).Sum() % 64
			if slots[shard] >= size/64 {
				continue
			}
			slots[shard]++
			r := footprintReply(name, []int{1, 4, 1, 4}[n%4], typ)
			if !saveRespToCache(k, r, c.backend, 86400, nil) {
				t.Fatal("lost entry", n)
			}
			n++
		}
		if c.backend.Len() != size {
			t.Fatal("capacity", c.backend.Len())
		}
	}
	runtime.GC()
	runtime.ReadMemStats(&after)
	for _, c := range caches {
		if c.backend.Len() != size {
			t.Fatal("cache changed after GC")
		}
		err := c.backend.Range(func(k key, v *item, keep time.Time) error {
			r, stale := cachedResponse(v, v.storedTime.Add(time.Second), true, 5)
			if r == nil || stale || r.Answer[0].Header().Ttl != map[int]uint32{1: 7199, 5: 899}[len(r.Answer)] || scopedKey(new(dns.Msg).SetQuestion(r.Question[0].Name, r.Question[0].Qtype), k[0]&nativeBit != 0) != string(k) {
				return fmt.Errorf("entry mismatch, %q", k)
			}
			return nil
		})
		if err != nil {
			t.Fatal(err)
		}
	}
	t.Logf("entries=%d heap_delta_bytes=%d objects_delta=%d", len(caches)*size, after.HeapAlloc-before.HeapAlloc, after.HeapObjects-before.HeapObjects)
	runtime.KeepAlive(caches)
}

var footprintSink *dns.Msg

func BenchmarkXWRTFootprint(b *testing.B) {
	for _, n := range []int{1, 4, 12} {
		r := footprintReply("a.example.org.", n, dns.TypeA)
		k := getMsgKey(new(dns.Msg).SetQuestion("a.example.org.", dns.TypeA))
		c := NewCache(&Args{Size: 16384, LazyCacheTTL: 86400}, Opts{})
		defer c.Close()
		saveRespToCache(k, r, c.backend, 86400, nil)
		b.Run(fmt.Sprintf("store-%d", n), func(b *testing.B) {
			b.ReportAllocs()
			for b.Loop() {
				saveRespToCache(k, r, c.backend, 86400, nil)
			}
		})
		b.Run(fmt.Sprintf("hit-%d", n), func(b *testing.B) {
			b.ReportAllocs()
			for b.Loop() {
				v, _, ok := c.backend.Get(key(k))
				if !ok {
					b.Fatal("entry lost")
				}
				footprintSink, _ = cachedResponse(v, v.storedTime.Add(time.Second), true, 5)
			}
		})
	}
}
