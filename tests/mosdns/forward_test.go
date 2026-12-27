package fastforward

import (
	"context"
	"errors"
	"sync/atomic"
	"testing"
	"testing/synctest"
	"time"

	"github.com/IrineSistiana/mosdns/v5/pkg/pool"
	"github.com/IrineSistiana/mosdns/v5/pkg/query_context"
	"github.com/miekg/dns"
)

type endpoint func(context.Context, []byte) (*[]byte, error)

func (e endpoint) ExchangeContext(ctx context.Context, q []byte) (*[]byte, error) { return e(ctx, q) }
func (e endpoint) Close() error                                                   { return nil }

func pair(primary, backup endpoint) *Forward {
	f := &Forward{args: &Args{Concurrent: 2, HedgeMS: 1000}}
	for i, e := range []endpoint{primary, backup} {
		w := newWrapper(i, UpstreamConfig{Addr: []string{"https://a.test", "https://b.test"}[i]}, "fixture")
		w.u = e
		f.us = append(f.us, w)
	}
	f.samples.Store(1) // Previous race selected primary.
	return f
}

func question() *query_context.Context {
	q := new(dns.Msg).SetQuestion("edge.example.", dns.TypeA)
	q.Id = 91
	return query_context.NewContext(q)
}

func answer(edit func(*dns.Msg)) endpoint {
	return func(ctx context.Context, payload []byte) (*[]byte, error) {
		q := new(dns.Msg)
		if err := q.Unpack(payload); err != nil {
			return nil, err
		}
		r := new(dns.Msg).SetReply(q)
		if edit != nil {
			edit(r)
		}
		return pool.PackBuffer(r)
	}
}

func TestXWRTHedge(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		var first, second atomic.Int32
		block := make(chan struct{})
		primary := func(ctx context.Context, q []byte) (*[]byte, error) {
			if first.Add(1) == 1 {
				return answer(nil)(ctx, q)
			}
			<-ctx.Done()
			close(block)
			return nil, context.Cause(ctx)
		}
		backup := func(ctx context.Context, q []byte) (*[]byte, error) {
			second.Add(1)
			return answer(nil)(ctx, q)
		}
		f := pair(primary, backup)
		if err := f.Exec(t.Context(), question()); err != nil || first.Load() != 1 || second.Load() != 0 {
			t.Fatal("duplicate upstream on a fast reply", err)
		}
		f.args.HedgeMS = 5
		q := question()
		if err := f.Exec(t.Context(), q); err != nil || q.R().Id != 91 || q.UpstreamSelected.Addr != "https://b.test" {
			t.Fatal("stalled primary", err)
		}
		select {
		case <-block:
		case <-time.After(time.Second):
			t.Fatal("loser never canceled")
		}
		f.args.HedgeMS = 1000
		if err := f.Exec(t.Context(), question()); err != nil || first.Load() != 2 || second.Load() != 2 {
			t.Fatal("winner not retained", err)
		}
	})
}

func TestXWRTFixedFailover(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		var calls atomic.Int32
		f := pair(answer(nil), func(ctx context.Context, q []byte) (*[]byte, error) {
			calls.Add(1)
			return answer(nil)(ctx, q)
		})
		f.args.HedgeMS, f.args.FailoverMS = 0, 150
		f.samples.Store(0)
		check := func(addr string, wait time.Duration, attempts int32) {
			t.Helper()
			start := time.Now()
			q := question()
			if err := f.Exec(t.Context(), q); err != nil || q.UpstreamSelected.Addr != addr {
				t.Fatal("expected", addr, err)
			}
			synctest.Wait()
			if time.Since(start) != wait || calls.Load() != attempts {
				t.Fatal("unexpected delay or backup request", time.Since(start), calls.Load())
			}
		}
		for range probeInterval + 1 {
			check("https://a.test", 0, 0)
		}
		f.us[0].u = answer(func(r *dns.Msg) { r.Rcode = dns.RcodeNameError })
		check("https://a.test", 0, 0)
		f.us[0].u = answer(func(r *dns.Msg) { r.Rcode = dns.RcodeServerFailure })
		check("https://b.test", 0, 1)
		f.us[0].u = endpoint(func(ctx context.Context, _ []byte) (*[]byte, error) {
			<-ctx.Done()
			return nil, ctx.Err()
		})
		check("https://b.test", 150*time.Millisecond, 2)
		ctx, cancel := context.WithTimeout(t.Context(), 60*time.Millisecond)
		defer cancel()
		start := time.Now()
		if err := f.Exec(ctx, question()); err != nil || time.Since(start) != 30*time.Millisecond {
			t.Fatal("no time for backup under a short deadline", err)
		}
		synctest.Wait()
		f.us[0].u = answer(nil)
		check("https://a.test", 0, 3)
	})
}

func TestXWRTFailover(t *testing.T) {
	for name, bad := range map[string]endpoint{
		"transport":      func(context.Context, []byte) (*[]byte, error) { return nil, errors.New("offline") },
		"servfail":       answer(func(r *dns.Msg) { r.Rcode = dns.RcodeServerFailure }),
		"truncated":      answer(func(r *dns.Msg) { r.Truncated = true }),
		"wrong-question": answer(func(r *dns.Msg) { r.Question[0].Name = "other.example." }),
		"wrong-type":     answer(func(r *dns.Msg) { r.Question[0].Qtype = dns.TypeMX }),
		"wrong-id":       answer(func(r *dns.Msg) { r.Id++ }),
		"not-response":   answer(func(r *dns.Msg) { r.Response = false }),
	} {
		t.Run(name, func(t *testing.T) {
			f := pair(bad, answer(func(r *dns.Msg) { r.Rcode = dns.RcodeNameError }))
			ctx, cancel := context.WithTimeout(t.Context(), 500*time.Millisecond)
			defer cancel()
			q := question()
			if err := f.Exec(ctx, q); err != nil || q.R().Rcode != dns.RcodeNameError || q.UpstreamSelected.Addr != "https://b.test" {
				t.Fatal("bad reply won or failed to trigger immediate retry", err)
			}
		})
	}
}

func TestXWRTDeadline(t *testing.T) {
	ctx, cancel := context.WithCancel(t.Context())
	var attempts atomic.Int32
	exchange := func(ctx context.Context, q []byte) (*[]byte, error) {
		attempts.Add(1)
		cancel()
		return nil, ctx.Err()
	}
	f := pair(exchange, exchange)
	if err := f.Exec(ctx, question()); !errors.Is(err, context.Canceled) || attempts.Load() != 1 {
		t.Fatal("cancellation triggered another request", err)
	}
}

func TestXWRTAdaptiveHedge(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		var calls atomic.Int32
		delay := func(ms int) endpoint {
			return func(ctx context.Context, q []byte) (*[]byte, error) {
				calls.Add(1)
				select {
				case <-time.After(time.Duration(ms) * time.Millisecond):
					return answer(nil)(ctx, q)
				case <-ctx.Done():
					return nil, ctx.Err()
				}
			}
		}
		f := pair(delay(50), delay(80))
		f.samples.Store(0)
		f.args.HedgeMS = 20
		for range 256 {
			started := time.Now()
			if err := f.Exec(t.Context(), question()); err != nil || time.Since(started) != 50*time.Millisecond {
				t.Fatal("preferred latency", err, time.Since(started))
			}
		}
		synctest.Wait()
		if n := calls.Load(); n <= 256 || n > 272 {
			t.Fatal("missing path samples or excessive duplicate calls", n)
		}
		// A page load fans out to several cold names on the same slow path.
		done := make(chan error, 4)
		for range cap(done) {
			go func() { done <- f.Exec(t.Context(), question()) }()
		}
		for range cap(done) {
			if err := <-done; err != nil {
				t.Fatal(err)
			}
		}
		synctest.Wait()
		f.us[1].u = delay(25)
		calls.Store(0)
		for range 16 {
			started := time.Now()
			if err := f.Exec(t.Context(), question()); err != nil || time.Since(started) != 25*time.Millisecond {
				t.Fatal("missed faster endpoint after a burst", err, time.Since(started))
			}
		}
		synctest.Wait()
		if n := calls.Load(); n < 17 || n > 20 {
			t.Fatal("burst should race at most one more batch", n)
		}
		// A tight deadline cannot wait for the learned head start.
		f = pair(delay(90), delay(30))
		f.args.HedgeMS = 10
		ctx, cancel := context.WithTimeout(t.Context(), 37*time.Millisecond)
		defer cancel()
		if err := f.Exec(ctx, question()); err != nil {
			t.Fatal("missed caller deadline", err)
		}
	})
}
