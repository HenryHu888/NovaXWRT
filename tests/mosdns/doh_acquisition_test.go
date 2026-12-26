// Run in the patched MosDNS pkg/upstream directory. No external servers.
package upstream

import (
	"context"
	"errors"
	"net/http"
	"net/http/httptrace"
	"testing"
	"time"
)

type roundTripFunc func(*http.Request) (*http.Response, error)

func (f roundTripFunc) RoundTrip(r *http.Request) (*http.Response, error) { return f(r) }

func TestNovaAcquire(t *testing.T) {
	errDial := errors.New("fixture")
	entered := make(chan struct{}, 3)
	done := make(chan error, 2)
	next := make(chan struct{})
	rt := shareDoH(roundTripFunc(func(r *http.Request) (*http.Response, error) {
		entered <- struct{}{}
		<-next
		return nil, errDial
	}))
	req, _ := http.NewRequest("GET", "https://fixture.invalid/", nil)
	for i := 0; i < 2; i++ {
		go func() { _, err := rt.RoundTrip(req); done <- err }()
	}
	for i := 0; i < 2; i++ {
		select {
		case <-entered:
		case <-time.After(time.Second):
			t.Fatal("missing dial")
		}
	}
	ctx, cancel := context.WithTimeout(context.Background(), 20*time.Millisecond)
	defer cancel()
	_, err := rt.RoundTrip(req.WithContext(ctx))
	if !errors.Is(err, context.DeadlineExceeded) {
		t.Fatalf("queued request: %v", err)
	}
	close(next)
	for i := 0; i < 2; i++ {
		if err := <-done; !errors.Is(err, errDial) {
			t.Fatal(err)
		}
	}
	// Both failed attempts must release their permits.
	if n := len(rt.(*dohAcquisition).pending); n != 0 || len(rt.(*dohAcquisition).reserve) != 0 {
		t.Fatalf("%d permits leaked", n)
	}
}

func TestNovaRetryAndFallback(t *testing.T) {
	sentinel := errors.New("no-network")
	rt := shareDoH(roundTripFunc(func(r *http.Request) (*http.Response, error) {
		if tr := httptrace.ContextClientTrace(r.Context()); tr != nil {
			tr.GotConn(httptrace.GotConnInfo{})
			tr.GotConn(httptrace.GotConnInfo{})
		}
		return nil, sentinel
	}))
	req, _ := http.NewRequest("GET", "https://fixture.invalid/", nil)
	for i := 0; i < 3; i++ {
		if _, err := rt.RoundTrip(req); !errors.Is(err, sentinel) {
			t.Fatal(err)
		}
	}
	acq := rt.(*dohAcquisition)
	if len(acq.pending) != 0 {
		t.Fatal("permit leak")
	}
	select {
	case <-acq.http1:
	default:
		t.Fatal("fallback not active")
	}
}

func TestNovaDelayedReserve(t *testing.T) {
	entered := make(chan struct{}, 5)
	stop := make(chan struct{})
	sentinel := errors.New("stalled")
	rt := shareDoH(roundTripFunc(func(r *http.Request) (*http.Response, error) {
		entered <- struct{}{}
		<-stop
		return nil, sentinel
	})).(*dohAcquisition)
	req, _ := http.NewRequest("GET", "https://fixture.invalid/", nil)
	results := make(chan error, 4)
	start := func() { go func() { _, err := rt.RoundTrip(req); results <- err }() }
	waitEntered := func(limit time.Duration) {
		t.Helper()
		select {
		case <-entered:
		case <-time.After(limit):
			t.Fatal("missing connection")
		}
	}
	start()
	start()
	waitEntered(time.Second)
	waitEntered(time.Second)
	start()
	start()
	select {
	case <-entered:
		t.Fatal("no delay")
	case <-time.After(100 * time.Millisecond):
	}
	waitEntered(time.Second)
	select {
	case <-entered:
		t.Fatal("more than one reserve slot")
	case <-time.After(300 * time.Millisecond):
	}
	close(stop)
	for range 4 {
		select {
		case err := <-results:
			if !errors.Is(err, sentinel) {
				t.Fatal(err)
			}
		case <-time.After(time.Second):
			t.Fatal("blocked after release")
		}
	}
	if len(rt.pending) != 0 || len(rt.reserve) != 0 {
		t.Fatal("slot leak")
	}
}
