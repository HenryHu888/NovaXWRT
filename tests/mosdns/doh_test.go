package doh

import (
	"bytes"
	"context"
	"errors"
	"io"
	"net/http"
	"testing"
	"time"

	"github.com/IrineSistiana/mosdns/v5/pkg/pool"
	"github.com/miekg/dns"
)

type transport func(*http.Request) (*http.Response, error)

func (f transport) RoundTrip(r *http.Request) (*http.Response, error) { return f(r) }

func TestXWRTDoHCancel(t *testing.T) {
	ctx, cancel := context.WithCancel(t.Context())
	defer cancel()
	stopped := make(chan struct{})
	u, err := NewUpstream("https://resolver.test/dns-query", transport(func(req *http.Request) (*http.Response, error) {
		cancel()
		<-req.Context().Done()
		close(stopped)
		return nil, context.Cause(req.Context())
	}), nil)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := u.ExchangeContext(ctx, make([]byte, 12)); !errors.Is(err, context.Canceled) {
		t.Fatal(err)
	}
	select {
	case <-stopped:
	case <-time.After(time.Second):
		t.Fatal("request outlived caller")
	}
}

func TestXWRTDoHEnvelope(t *testing.T) {
	for _, tc := range []struct {
		code  int
		typ   string
		size  int
		valid bool
	}{
		{200, "application/dns-message", 12, true},
		{200, "application/dns-message; x=1", dns.MaxMsgSize, true},
		{302, "application/dns-message", 12, false},
		{200, "text/html", 12, false},
		{200, "application/dns-message", 11, false},
		{200, "application/dns-message", dns.MaxMsgSize + 1, false},
	} {
		u, err := NewUpstream("https://resolver.test/dns-query", transport(func(req *http.Request) (*http.Response, error) {
			return &http.Response{StatusCode: tc.code, Header: http.Header{"Content-Type": {tc.typ}}, Body: io.NopCloser(bytes.NewReader(make([]byte, tc.size)))}, nil
		}), nil)
		if err != nil {
			t.Fatal(err)
		}
		q := make([]byte, 12)
		q[0], q[1] = 12, 34
		r, err := u.ExchangeContext(t.Context(), q)
		if (err == nil) != tc.valid {
			t.Fatalf("%v: %v", tc, err)
		}
		if r != nil {
			if (*r)[0] != 12 || (*r)[1] != 34 {
				t.Fatal("ID not restored")
			}
			pool.ReleaseBuf(r)
		}
	}
}
