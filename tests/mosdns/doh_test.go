package doh

import (
	"bytes"
	"context"
	"encoding/base64"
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

func agedReply(t *testing.T, query, reply *dns.Msg, age string) *dns.Msg {
	t.Helper()
	wire, err := query.Pack()
	if err != nil {
		t.Fatal(err)
	}
	body, err := reply.Pack()
	if err != nil {
		t.Fatal(err)
	}
	u, err := NewUpstream("https://resolver.test/dns-query", transport(func(req *http.Request) (*http.Response, error) {
		sent, err := base64.RawURLEncoding.DecodeString(req.URL.Query().Get("dns"))
		if err != nil || len(sent) != len(wire) || sent[0] != 0 || sent[1] != 0 || !bytes.Equal(sent[2:], wire[2:]) {
			t.Fatal("unexpected DoH query", err)
		}
		headers := http.Header{"Content-Type": {"application/dns-message"}, "Age": {age}}
		return &http.Response{StatusCode: 200, Header: headers, Body: io.NopCloser(bytes.NewReader(body))}, nil
	}), nil)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := u.ExchangeContext(t.Context(), wire[:1]); err == nil {
		t.Fatal("accepted incomplete question")
	}
	buf, err := u.ExchangeContext(t.Context(), wire)
	if err != nil {
		t.Fatal(err)
	}
	defer pool.ReleaseBuf(buf)
	var got dns.Msg
	if err := got.Unpack(*buf); err != nil || got.Id != query.Id {
		t.Fatal("invalid response or changed ID", err)
	}
	return &got
}

func TestXWRTDoHAge(t *testing.T) {
	query := new(dns.Msg).SetQuestion("age.example.", dns.TypeA)
	query.Id = 179
	reply := new(dns.Msg).SetReply(query)
	reply.Compress = true
	record := func(text string) []dns.RR {
		rr, err := dns.NewRR(text)
		if err != nil {
			t.Fatal(err)
		}
		return []dns.RR{rr}
	}
	reply.Answer = record("age.example. 600 IN A 192.0.2.1")
	reply.Ns = record("example. 100 IN NS ns.example.")
	reply.Extra = record("ns.example. 0 IN A 192.0.2.2")
	reply.SetEdns0(1232, true)
	for _, tc := range []struct {
		age     string
		seconds uint32
	}{
		{"", 0}, {"0", 0}, {"250", 250}, {"100, 225", 100}, {" 1 ", 1},
		{"-1", 0}, {"12s", 0}, {"600", 600}, {"999999999999999999999", 600},
	} {
		got := agedReply(t, query, reply, tc.age)
		if got.IsEdns0() == nil || !got.IsEdns0().Do() {
			t.Fatal("OPT changed")
		}
		if got.Answer[0].Header().Ttl != 600-tc.seconds || got.Ns[0].Header().Ttl != 100-min(100, tc.seconds) ||
			got.Extra[0].Header().Ttl != 0 {
			t.Fatalf("incorrect TTL for Age %q: %v", tc.age, got)
		}
	}
}

func TestXWRTDoHNegativeAge(t *testing.T) {
	q := new(dns.Msg).SetQuestion("alias.example.", dns.TypeA)
	header := func(name string, typ uint16) dns.RR_Header {
		return dns.RR_Header{Name: name, Rrtype: typ, Class: dns.ClassINET, Ttl: 20}
	}
	alias := &dns.CNAME{Hdr: header("alias.example.", dns.TypeCNAME), Target: "end.example."}
	address := &dns.A{Hdr: header("end.example.", dns.TypeA), A: []byte{192, 0, 2, 1}}
	for _, tc := range []struct {
		rcode  int
		answer []dns.RR
		age    string
		want   uint32
	}{
		{dns.RcodeNameError, nil, "2", 1},
		{dns.RcodeSuccess, nil, "5", 0},
		{dns.RcodeSuccess, []dns.RR{alias}, "2", 1},
		{dns.RcodeSuccess, []dns.RR{alias, address}, "2", 18},
	} {
		r := new(dns.Msg).SetRcode(q, tc.rcode)
		r.Answer = tc.answer
		r.Ns = []dns.RR{&dns.SOA{Hdr: header("example.", dns.TypeSOA), Ns: "ns.example.", Mbox: "hostmaster.example.", Minttl: 3}}
		got := agedReply(t, q, r, tc.age)
		if len(got.Ns) != 1 || got.Ns[0].Header().Ttl != tc.want || got.Ns[0].(*dns.SOA).Minttl != 3 {
			t.Fatalf("SOA lifetime for %v: %v", tc, got)
		}
	}
}
