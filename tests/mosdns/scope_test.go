// SPDX-License-Identifier: GPL-3.0-or-later
package xwrt

import (
	"context"
	"github.com/IrineSistiana/mosdns/v5/pkg/matcher/domain"
	"github.com/IrineSistiana/mosdns/v5/pkg/query_context"
	"github.com/IrineSistiana/mosdns/v5/plugin/executable/cache"
	"github.com/IrineSistiana/mosdns/v5/plugin/executable/sequence"
	"github.com/miekg/dns"
	"strings"
	"testing"
)

func TestXWRTDeviceScope(t *testing.T) {
	allowed, forced := domain.NewDomainMixMatcher(), domain.NewDomainMixMatcher()
	allowed.Add("domain:listed.test", struct{}{})
	forced.Add("full:force.listed.test", struct{}{})
	a, b := mac{2, 0, 0, 0, 0, 1}, mac{2, 0, 0, 0, 0, 2}
	clients := map[mac]*client{a: {source: a}, b: {source: b}}
	grants := new(record)
	g := gate{&policy{allowed: allowed, forced: forced, grants: grants}, "trust"}
	g.state.changed = make(chan struct{}, 1)
	publish := func(dual bool) {
		g.state.publish(&deviceState{prefix: "2001:db8::/64", clients: clients, dual: map[mac]bool{a: dual}})
	}
	publish(true)
	c := cache.NewCache(&cache.Args{CoalesceMisses: true}, cache.Opts{})
	defer c.Close()
	lookups := 0
	next := sequence.NewChainWalker([]*sequence.ChainNode{{RE: c}, {E: sequence.ExecutableFunc(func(_ context.Context, q *query_context.Context) error {
		if q.R() != nil {
			return nil
		}
		lookups++
		question := q.QQuestion()
		rr := "AAAA 3fff::10"
		switch question.Qtype {
		case dns.TypeA:
			rr = "A 192.0.2.1"
		case dns.TypeSVCB, dns.TypeHTTPS:
			rr = dns.TypeToString[question.Qtype] + " 1 . alpn=h2 ipv6hint=3fff::11"
		}
		if question.Name == "late.test." {
			publish(false)
		}
		rec, err := dns.NewRR(question.Name + " 120 IN " + rr)
		if err != nil {
			t.Fatal(err)
		}
		r := new(dns.Msg).SetReply(q.Q())
		r.Answer = []dns.RR{rec}
		q.SetResponse(r)
		return nil
	})}}, nil)
	check := func(id byte, name string, typ uint16, want string) {
		t.Helper()
		q := request(name, typ, id)
		if err := g.Exec(context.Background(), q, next); err != nil {
			t.Fatal(err)
		}
		got := q.R().Answer
		if want == "" && len(got) != 0 || want != "" && (len(got) != 1 || !strings.Contains(got[0].String(), want)) {
			t.Fatalf("%d %s %d want %q got %v", id, name, typ, want, got)
		}
		if id == 2 && len(got) > 0 && strings.Contains(got[0].String(), "ipv6hint") {
			t.Fatal("hint without a matching address grant")
		}
	}
	for _, typ := range []uint16{dns.TypeAAAA, dns.TypeHTTPS, dns.TypeSVCB} {
		want := "ipv6hint"
		if typ == dns.TypeAAAA {
			want = "3fff::10"
		}
		check(1, "dual.test.", typ, want)
		n := lookups
		check(2, "dual.test.", typ, "")
		check(3, "dual.test.", typ, "")
		check(255, "dual.test.", typ, "")
		check(1, "dual.test.", typ, want)
		if lookups != n {
			t.Fatalf("unnecessary upstream query for %d", typ)
		}
	}
	check(1, "dual.test.", dns.TypeA, "192.0.2.1")
	check(1, "force.listed.test.", dns.TypeA, "")
	check(1, "force.listed.test.", dns.TypeHTTPS, "")
	check(2, "alias.listed.test.", dns.TypeHTTPS, "alpn")
	check(1, "alias.listed.test.", dns.TypeHTTPS, "ipv6hint")
	check(2, "alias.listed.test.", dns.TypeHTTPS, "alpn")
	check(1, "late.test.", dns.TypeAAAA, "")
	check(1, "dual.test.", dns.TypeAAAA, "")
	if len(grants.n)+len(grants.f) != 0 {
		t.Fatal("unlisted answer left a grant")
	}
	check(1, "force.listed.test.", dns.TypeAAAA, "3fff::10")
	if len(grants.n) != 1 || grants.n[0].source != a {
		t.Fatal("lost listed permission")
	}
}

func TestXWRTMandatoryHint(t *testing.T) {
	v, e := dns.NewRR("svc.test. 30 IN SVCB 1 . mandatory=ipv6hint ipv6hint=3fff::1")
	if e != nil {
		t.Fatal(e)
	}
	r := &dns.Msg{Answer: []dns.RR{v}}
	r.AuthenticatedData = true
	stripUnverifiedHints(r)
	if r.AuthenticatedData || len(r.Answer) != 0 {
		t.Fatal(r)
	}
}
