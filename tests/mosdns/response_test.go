// Run in the patched MosDNS plugin/executable/cache directory.
package cache

import (
	"github.com/miekg/dns"
	"testing"
	"time"
)

func TestNovaCacheSnapshot(t *testing.T) {
	start := time.Now()
	m := new(dns.Msg)
	m.SetQuestion("device.example.org.", dns.TypeA)
	a, err := dns.NewRR("device.example.org. 30 IN A 192.0.2.1")
	if err != nil {
		t.Fatal(err)
	}
	m.Answer = []dns.RR{a}
	v := &item{storedTime: start, expirationTime: start.Add(30 * time.Second), resp: m}
	got, stale := cachedResponse(v, start.Add(10*time.Second), true, 5)
	if stale || got.Answer[0].Header().Ttl != 20 || got == m {
		t.Fatal("fresh TTL or alias")
	}
	got.Id++
	if m.Id == got.Id || m.Answer[0].Header().Ttl != 30 {
		t.Fatal("mutated entry")
	}
	if x, l := cachedResponse(v, start.Add(time.Minute), true, 5); !l || x.Answer[0].Header().Ttl != 5 {
		t.Fatal("lazy TTL")
	}
	if x, l := cachedResponse(v, start.Add(time.Minute), false, 5); l || x != nil {
		t.Fatal("expired hit")
	}
}
