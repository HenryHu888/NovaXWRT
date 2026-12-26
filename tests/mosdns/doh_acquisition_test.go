// Run in the patched MosDNS pkg/upstream directory. No external servers.
package upstream

import (
	"context"
	"errors"
	"net"
	"net/http"
	"net/http/httptest"
	"net/http/httptrace"
	"sync/atomic"
	"testing"
	"time"

	"golang.org/x/net/http2"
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
	}), nil)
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
	}), nil)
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
	}), nil).(*dohAcquisition)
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

// Attach to the actual Go connection pool. A warm request must finish even
// when both cold slots and the late reserve are occupied. Test both the
// GET path and an upstream 503 without retrying an application response.
func TestNovaWarmPool(t *testing.T) {
	var count atomic.Int32
	server := httptest.NewUnstartedServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.ProtoMajor != 2 {
			t.Errorf("wanted HTTP/2")
		}
		count.Add(1)
		if r.URL.Path == "/offline" {
			w.WriteHeader(503)
			return
		}
		w.WriteHeader(204)
	}))
	server.EnableHTTP2 = true
	server.StartTLS()
	defer server.Close()
	var dials atomic.Int32
	tr := &http.Transport{TLSClientConfig: server.Client().Transport.(*http.Transport).TLSClientConfig.Clone(),
		DialContext: func(ctx context.Context, network, addr string) (net.Conn, error) {
			dials.Add(1)
			return (&net.Dialer{}).DialContext(ctx, network, addr)
		}}
	h2, err := http2.ConfigureTransports(tr)
	if err != nil {
		t.Fatal(err)
	}
	defer tr.CloseIdleConnections()
	pool := reuseH2(tr, h2).(*dohAcquisition)
	get := func(path string, code int) {
		ctx, cancel := context.WithTimeout(context.Background(), time.Second)
		defer cancel()
		req, _ := http.NewRequestWithContext(ctx, "GET", server.URL+path, nil)
		res, err := pool.RoundTrip(req)
		if err != nil {
			t.Fatal(err)
		}
		res.Body.Close()
		if res.StatusCode != code {
			t.Fatal(res.StatusCode)
		}
	}
	get("/", 204)
	pool.pending <- struct{}{}
	pool.pending <- struct{}{}
	pool.reserve <- struct{}{}
	get("/offline", 503)
	get("/", 204)
	if count.Load() != 3 || dials.Load() != 1 {
		t.Fatal(count.Load(), dials.Load())
	}
	<-pool.pending
	<-pool.pending
	<-pool.reserve
	tr.CloseIdleConnections()
	get("/", 204)
	if count.Load() != 4 || dials.Load() != 2 {
		t.Fatal(count.Load(), dials.Load())
	}
}
