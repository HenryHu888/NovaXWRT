// Run in the patched MosDNS plugin/executable/cache directory.
package cache

import (
	"bytes"
	"context"
	"errors"
	"sync/atomic"
	"testing"
	"time"

	"github.com/IrineSistiana/mosdns/v5/pkg/query_context"
	"github.com/IrineSistiana/mosdns/v5/plugin/executable/sequence"
	"github.com/miekg/dns"
)

func novaQuestion(id uint16, typ uint16) *query_context.Context {
	q := new(dns.Msg)
	q.SetQuestion("host.example.org.", typ)
	q.Id = id
	return query_context.NewContext(q)
}

func TestNovaPrefetchVariant(t *testing.T) {
	c := NewCache(&Args{Size: 64, CoalesceMisses: true}, Opts{})
	defer c.Close()
	for bits := byte(0); bits < 8; bits++ {
		q := novaQuestion(1, dns.TypeAAAA)
		q.Q().AuthenticatedData = bits&1 != 0
		q.Q().CheckingDisabled = bits&2 != 0
		if bits&4 != 0 {
			q.QOpt().SetDo()
		}
		want := getMsgKey(q.Q())
		r := new(dns.Msg)
		r.SetReply(q.Q())
		seen := make(chan string, 1)
		next := sequence.NewChainWalker([]*sequence.ChainNode{{E: sequence.ExecutableFunc(func(_ context.Context, refresh *query_context.Context) error {
			seen <- getMsgKey(refresh.Q())
			return nil
		})}}, nil)
		c.doPrefetch(want, &item{resp: r}, 5, &next)
		select {
		case got := <-seen:
			if got != want {
				t.Fatalf("changed upstream flags for variant %d", bits)
			}
		case <-time.After(2 * time.Second):
			t.Fatalf("missing refresh for variant %d", bits)
		}
	}
}

func TestNovaMissPublication(t *testing.T) {
	for _, typ := range []uint16{dns.TypeA, dns.TypeAAAA} {
		c := NewCache(&Args{Size: 64, CoalesceMisses: true}, Opts{})
		defer c.Close()
		var count, hits atomic.Int32
		ready, release := make(chan struct{}), make(chan struct{})
		exec := sequence.ExecutableFunc(func(ctx context.Context, q *query_context.Context) error {
			if q.R() != nil {
				hits.Add(1)
				return nil
			} // managed continuation, including AAAA bookkeeping
			if count.Add(1) == 1 {
				close(ready)
			}
			<-release
			r := new(dns.Msg)
			r.SetReply(q.Q())
			rr := "host.example.org. 30 IN A 192.0.2.1"
			if typ == dns.TypeAAAA {
				rr = "host.example.org. 30 IN AAAA 2001:db8::1"
			}
			a, err := dns.NewRR(rr)
			if err != nil {
				return err
			}
			r.Answer = []dns.RR{a}
			q.SetResponse(r)
			return nil
		})
		next := sequence.NewChainWalker([]*sequence.ChainNode{{E: exec}}, nil)
		end := make(chan error, 32)
		for i := 1; i <= 32; i++ {
			go func(i uint16) {
				q := novaQuestion(i, typ)
				err := c.Exec(context.Background(), q, next)
				if err == nil && (q.R() == nil || q.R().Id != i || len(q.R().Answer) != 1 || q.R().Answer[0].Header().Ttl == 0) {
					err = errors.New("bad private answer")
				}
				if err == nil {
					q.R().Answer[0].Header().Ttl = 0
				}
				end <- err
			}(uint16(i))
		}
		<-ready
		ctx, cancel := context.WithCancel(context.Background())
		cancel()
		if err := c.Exec(ctx, novaQuestion(99, typ), next); !errors.Is(err, context.Canceled) {
			t.Fatal(err)
		}
		close(release)
		for range 32 {
			if err := <-end; err != nil {
				t.Fatal(err)
			}
		}
		if count.Load() != 1 || hits.Load() != 31 || len(c.misses) != 0 {
			t.Fatal("unexpected fanout", count.Load(), hits.Load())
		}
		var dump bytes.Buffer
		if _, err := c.writeDump(&dump); err != nil {
			t.Fatal(err)
		}
		c.Flush()
		if _, err := c.readDump(&dump); err != nil {
			t.Fatal(err)
		}
		q := novaQuestion(123, typ)
		if err := c.Exec(context.Background(), q, next); err != nil || q.R().Answer[0].Header().Ttl < 25 || count.Load() != 1 {
			t.Fatal("restored TTL or extra miss")
		}
	}
}

func TestNovaUnpublished(t *testing.T) {
	for _, state := range []string{"error", "zero", "truncated"} {
		c := NewCache(&Args{CoalesceMisses: true}, Opts{})
		defer c.Close()
		var count int
		next := sequence.NewChainWalker([]*sequence.ChainNode{{E: sequence.ExecutableFunc(func(_ context.Context, q *query_context.Context) error {
			count++
			if state == "error" {
				return context.DeadlineExceeded
			}
			r := new(dns.Msg)
			r.SetReply(q.Q())
			a, _ := dns.NewRR("host.example.org. 10 IN A 192.0.2.1")
			if state == "zero" {
				a.Header().Ttl = 0
			} else {
				r.Truncated = true
			}
			r.Answer = []dns.RR{a}
			q.SetResponse(r)
			return nil
		})}}, nil)
		for range 3 {
			ctx, cancel := context.WithTimeout(context.Background(), time.Second)
			err := c.Exec(ctx, novaQuestion(1, dns.TypeA), next)
			cancel()
			if (state == "error") != (err != nil) {
				t.Fatal(state, err)
			}
		}
		if count != 3 || len(c.misses) > 0 || c.updatedKey.Load() != 0 {
			t.Fatal("retained failed or uncacheable query", state)
		}
	}
}

func TestNovaKeyBoundaries(t *testing.T) {
	q := novaQuestion(1, dns.TypeA)
	if !ordinaryMiss(q) || getMsgKey(q.Q()) == getMsgKey(novaQuestion(2, dns.TypeCAA).Q()) {
		t.Fatal("A and CAA must be distinct")
	}
	for _, edit := range []func(*dns.Msg){
		func(m *dns.Msg) { m.Question[0].Qclass = dns.ClassCHAOS },
		func(m *dns.Msg) { m.RecursionDesired = false },
		func(m *dns.Msg) { m.CheckingDisabled = true },
		func(m *dns.Msg) { m.AuthenticatedData = true },
		func(m *dns.Msg) { m.SetEdns0(1232, true) },
		func(m *dns.Msg) { m.SetEdns0(1232, false); m.IsEdns0().Option = []dns.EDNS0{new(dns.EDNS0_SUBNET)} },
		func(m *dns.Msg) { m.Question[0].Qtype = dns.TypeCAA },
	} {
		r := new(dns.Msg)
		r.SetQuestion("host.example.org.", dns.TypeA)
		edit(r)
		if ordinaryMiss(query_context.NewContext(r)) {
			t.Fatal("coalesced non-ordinary request")
		}
	}
}

// Done is evaluated when a follower selects on the publication channel.
// Avoid using sleeps to guess when the follower has joined.
type novaObserved struct {
	context.Context
	waiting chan struct{}
}

func (c novaObserved) Done() <-chan struct{} {
	select {
	case c.waiting <- struct{}{}:
	default:
	}
	return c.Context.Done()
}

func TestNovaLeaderCancellation(t *testing.T) {
	for _, cause := range []error{context.Canceled, context.DeadlineExceeded} {
		c := NewCache(&Args{CoalesceMisses: true}, Opts{})
		defer c.Close()
		ctx, cancel := context.WithCancelCause(context.Background())
		leader, waiter := make(chan error, 1), make(chan error, 1)
		entered, waiting := make(chan struct{}), make(chan struct{}, 1)
		next := sequence.NewChainWalker([]*sequence.ChainNode{{E: sequence.ExecutableFunc(func(ctx context.Context, q *query_context.Context) error {
			if q.Q().Id == 1 {
				close(entered)
				<-ctx.Done()
				return context.Cause(ctx)
			}
			r := new(dns.Msg)
			r.SetReply(q.Q())
			rr := "host.example.org. 30 IN A 192.0.2.1"
			if q.QQuestion().Qtype == dns.TypeAAAA {
				rr = "host.example.org. 30 IN AAAA 2001:db8::1"
			}
			a, _ := dns.NewRR(rr)
			r.Answer = []dns.RR{a}
			q.SetResponse(r)
			return nil
		})}}, nil)
		go func() { leader <- c.Exec(ctx, novaQuestion(1, dns.TypeA), next) }()
		<-entered
		follower := novaQuestion(2, dns.TypeA)
		deadline, stop := context.WithTimeout(context.Background(), 2*time.Second)
		go func() { waiter <- c.Exec(novaObserved{deadline, waiting}, follower, next) }()
		select {
		case <-waiting:
		case <-deadline.Done():
			cancel(cause)
			stop()
			t.Fatal("follower did not wait")
		}
		// Same name, different type and a separate policy must finish while A is blocked.
		other := NewCache(&Args{CoalesceMisses: true}, Opts{})
		defer other.Close()
		for _, test := range []struct {
			cache *Cache
			typ   uint16
		}{{c, dns.TypeAAAA}, {other, dns.TypeA}} {
			q := novaQuestion(3, test.typ)
			if err := test.cache.Exec(deadline, q, next); err != nil || q.R().Answer[0].Header().Rrtype != test.typ || q.CacheState.Hit {
				t.Errorf("unrelated query shared a flight or a cache: %v", err)
			}
		}
		cancel(cause)
		if !errors.Is(<-leader, cause) || <-waiter != nil || follower.R().Id != 2 || follower.R().Answer[0].Header().Rrtype != dns.TypeA {
			t.Fatal("unpublished answer or waiter failed")
		}
		stop()
		if len(c.misses) != 0 {
			t.Fatal("orphaned miss")
		}
	}
}
