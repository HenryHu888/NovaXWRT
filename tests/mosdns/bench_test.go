package cache

import (
	"testing"
	"time"

	"github.com/miekg/dns"
)

var replySink *dns.Msg

func BenchmarkXWRTSnapshot(b *testing.B) {
	for _, addr := range []string{"A 192.0.2.1", "AAAA 3fff::1"} {
		rr, err := dns.NewRR("router.example. 60 IN " + addr)
		if err != nil {
			b.Fatal(err)
		}
		r := new(dns.Msg).SetQuestion("router.example.", rr.Header().Rrtype)
		r.Answer = []dns.RR{rr}
		t := time.Now()
		v := &item{resp: r, storedTime: t.Add(-time.Second), expirationTime: t.Add(time.Minute)}
		b.Run(dns.TypeToString[rr.Header().Rrtype]+"/store", func(b *testing.B) {
			entry := r.Copy().SetEdns0(1232, false)
			b.ReportAllocs()
			for b.Loop() {
				replySink = copyNoOpt(entry)
			}
		})
		b.Run(dns.TypeToString[rr.Header().Rrtype]+"/hit", func(b *testing.B) {
			b.ReportAllocs()
			for b.Loop() {
				replySink, _ = cachedResponse(v, t, true, 5)
			}
		})
	}
}
