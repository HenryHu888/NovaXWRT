package cache

import (
	"context"
	"net"
	"sync/atomic"
	"testing"
	"time"

	"github.com/IrineSistiana/mosdns/v5/pkg/query_context"
	"github.com/IrineSistiana/mosdns/v5/plugin/executable/sequence"
	"github.com/miekg/dns"
)

func address(q *query_context.Context, ttl uint32) *dns.Msg {
	r := new(dns.Msg).SetReply(q.Q())
	h := dns.RR_Header{Name: q.QQuestion().Name, Rrtype: q.QQuestion().Qtype, Class: dns.ClassINET, Ttl: ttl}
	if h.Rrtype == dns.TypeAAAA {
		r.Answer = []dns.RR{&dns.AAAA{Hdr: h, AAAA: net.ParseIP("3fff::1")}}
	} else {
		r.Answer = []dns.RR{&dns.A{Hdr: h, A: net.IP{192, 0, 2, 1}}}
	}
	return r
}

func walk(f func(context.Context, *query_context.Context) error) sequence.ChainWalker {
	return sequence.NewChainWalker([]*sequence.ChainNode{{E: sequence.ExecutableFunc(f)}}, nil)
}

func TestXWRTKeyAndPrivateAddress(t *testing.T) {
	for _, typ := range []uint16{dns.TypeA, dns.TypeAAAA} {
		c := NewCache(&Args{CoalesceMisses: true}, Opts{})
		defer c.Close()
		var requests int
		next := walk(func(_ context.Context, q *query_context.Context) error {
			if q.R() == nil {
				requests++
				q.SetResponse(address(q, 300))
			}
			return nil
		})
		for i, host := range []string{"host.example.org.", "HoSt.ExaMple.org.", "HOST.EXAMPLE.ORG."} {
			q := novaQuestion(uint16(i+1), typ)
			q.Q().Question[0].Name = host
			if err := c.Exec(t.Context(), q, next); err != nil {
				t.Fatal(err)
			}
			r := q.R()
			if r.Question[0].Name != host || r.Id != uint16(i+1) || r.Answer[0].Header().Ttl < 295 || requests != 1 {
				t.Fatal("case, ID, expiry or cache reuse", r, requests)
			}
			var ip net.IP
			switch rr := r.Answer[0].(type) {
			case *dns.A:
				ip = rr.A
			case *dns.AAAA:
				ip = rr.AAAA
			}
			if ip[len(ip)-1] != 1 {
				t.Fatal("shared answer storage")
			}
			ip[len(ip)-1] = 42
			r.Question[0].Name = "mutated."
			r.Answer[0].Header().Ttl = 1
		}
		edns := new(dns.Msg).SetQuestion("host.example.org.", typ).SetEdns0(1232, true)
		dnssec := query_context.NewContext(edns)
		if err := c.Exec(t.Context(), dnssec, next); err != nil || requests != 2 || !dnssec.QOpt().Do() {
			t.Fatal("merged DO variant", err)
		}
		for range 2 {
			q := new(dns.Msg).SetQuestion("host.example.org.", typ).SetEdns0(1232, false)
			q.IsEdns0().Option = []dns.EDNS0{&dns.EDNS0_SUBNET{Code: dns.EDNS0SUBNET, Family: 1, SourceNetmask: 24, Address: net.IPv4(192, 0, 2, 0)}}
			if err := c.Exec(t.Context(), query_context.NewContext(q), next); err != nil {
				t.Fatal(err)
			}
		}
		if requests != 4 {
			t.Fatal("ECS reused shared answer", requests)
		}
	}
}

func TestXWRTExpiry(t *testing.T) {
	c := NewCache(&Args{LazyCacheTTL: 15}, Opts{})
	defer c.Close()
	q := novaQuestion(1, dns.TypeA)
	k := getMsgKey(q.Q())
	save := func(r *dns.Msg, old *item) bool { return saveRespToCache(k, r, c.backend, 15, old) }
	if !save(address(q, 3600), nil) {
		t.Fatal("positive response skipped")
	}
	v, expiry, ok := c.backend.Get(key(k))
	if !ok || expiry.Before(v.expirationTime) {
		t.Fatal("stale setting truncated a fresh entry")
	}
	errReply := new(dns.Msg).SetRcode(q.Q(), dns.RcodeServerFailure)
	if save(errReply, v) {
		t.Fatal("cached outage")
	}
	if got, _, _ := c.backend.Get(key(k)); got != v {
		t.Fatal("lost good answer on outage")
	}
	for _, rcode := range []int{dns.RcodeNameError, dns.RcodeSuccess} {
		r := new(dns.Msg).SetRcode(q.Q(), rcode)
		if save(r, nil) {
			t.Fatal("negative response without SOA")
		}
		r.Ns = []dns.RR{&dns.SOA{Hdr: dns.RR_Header{Rrtype: dns.TypeSOA, Ttl: 100}, Minttl: 4}}
		if !save(r, nil) {
			t.Fatal("missing SOA-backed entry")
		}
		if r.Ns[0].Header().Ttl != 4 {
			t.Fatal("first negative reply outlives the cache entry")
		}
		got, until, ok := c.backend.Get(key(k))
		if !ok || until != got.expirationTime || until.Sub(got.storedTime) != 4*time.Second || got.resp.Ns[0].Header().Ttl != 4 {
			t.Fatal("negative expiry")
		}
	}
	if save(address(q, 60), v) {
		t.Fatal("late refresh overwrote newer answer")
	}
	c.Flush()
	if save(address(q, 60), v) || c.backend.Len() != 0 {
		t.Fatal("late refresh repopulated flushed policy")
	}
}

func TestXWRTRefreshBudget(t *testing.T) {
	c := NewCache(&Args{Size: 4096, LazyCacheTTL: 3600}, Opts{})
	defer c.Close()
	var calls atomic.Int32
	block := make(chan struct{})
	next := walk(func(ctx context.Context, q *query_context.Context) error {
		calls.Add(1)
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-block:
			q.SetResponse(new(dns.Msg).SetRcode(q.Q(), dns.RcodeServerFailure))
			return nil
		}
	})
	q := novaQuestion(7, dns.TypeA)
	k := getMsgKey(q.Q())
	v := &item{resp: address(q, 30)}
	for range 100 {
		c.doLazyUpdate(k, v, q, next)
	}
	if len(c.refreshSlots) != 1 {
		t.Errorf("duplicate stale refresh: %d", len(c.refreshSlots))
	}
	for range 100 {
		c.doLazyUpdate(k, &item{resp: address(q, 30)}, q, next)
	}
	if len(c.refreshSlots) != cap(c.refreshSlots) {
		t.Error("refresh budget")
	}
	close(block)
	deadline := time.Now().Add(2 * time.Second)
	for (len(c.refreshSlots) != 0 || v.refreshing.Load()) && time.Now().Before(deadline) {
		time.Sleep(time.Millisecond)
	}
	if int(calls.Load()) != cap(c.refreshSlots) || v.retryAfter.Load() == 0 {
		t.Fatal("unbounded retries", calls.Load())
	}
}

func TestXWRTHotRefresh(t *testing.T) {
	c := NewCache(&Args{Prefetch: true, PrefetchOnHit: true, PrefetchMinHits: 2, PrefetchBeforeExpire: 10}, Opts{})
	defer c.Close()
	q := novaQuestion(17, dns.TypeA)
	k := key(getMsgKey(q.Q()))
	now := time.Now()
	v := &item{resp: address(q, 60), storedTime: now.Add(-55 * time.Second), expirationTime: now.Add(5 * time.Second)}
	c.backend.Store(k, v, v.expirationTime)
	refresh := make(chan struct{}, 1)
	next := walk(func(ctx context.Context, q *query_context.Context) error {
		if q.R() == nil {
			q.SetResponse(address(q, 120))
			refresh <- struct{}{}
		}
		return nil
	})
	for i := 1; i <= 2; i++ {
		x := novaQuestion(uint16(i), dns.TypeA)
		if err := c.Exec(t.Context(), x, next); err != nil || !x.CacheState.Hit {
			t.Fatal("refresh blocked hit")
		}
		if i == 1 && v.refreshing.Load() {
			t.Fatal("prefetched before threshold")
		}
	}
	select {
	case <-refresh:
	case <-time.After(2 * time.Second):
		t.Fatal("no refresh")
	}
}

func TestXWRTCnameNoData(t *testing.T) {
	c := NewCache(&Args{LazyCacheTTL: 3600}, Opts{})
	defer c.Close()
	q := novaQuestion(4, dns.TypeA)
	k := getMsgKey(q.Q())
	r := new(dns.Msg).SetReply(q.Q())
	r.Answer = []dns.RR{&dns.CNAME{Hdr: dns.RR_Header{Rrtype: dns.TypeCNAME, Ttl: 60}, Target: "end.example."}}
	r.Ns = []dns.RR{&dns.SOA{Hdr: dns.RR_Header{Rrtype: dns.TypeSOA, Ttl: 45}, Minttl: 3}}
	if !saveRespToCache(k, r, c.backend, 3600, nil) {
		t.Fatal("missing alias answer")
	}
	v, keep, ok := c.backend.Get(key(k))
	if !ok || keep != v.expirationTime || keep.Sub(v.storedTime) != 3*time.Second || r.Ns[0].Header().Ttl != 3 {
		t.Fatal("negative alias kept beyond SOA lifetime")
	}
}

func TestXWRTStripOPT(t *testing.T) {
	for _, typ := range []uint16{dns.TypeA, dns.TypeAAAA} {
		q := novaQuestion(44, typ)
		r := address(q, 60).SetEdns0(1232, true)
		for count := 0; count <= 1; count++ {
			s := copyNoOpt(r)
			if len(s.Extra) != count || s.IsEdns0() != nil || r.IsEdns0() == nil || s.Answer[0] == r.Answer[0] {
				t.Fatal("cache snapshot must preserve private answers and drop OPT")
			}
			if count == 1 && s.Extra[0] == r.Extra[1] {
				t.Fatal("shared additional record")
			}
			r.Extra = append(r.Extra, r.Answer[0])
		}
	}
}
