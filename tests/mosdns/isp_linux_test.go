package fastforward

import (
	"net"
	"testing"

	"github.com/IrineSistiana/mosdns/v5/pkg/matcher/domain"
	qc "github.com/IrineSistiana/mosdns/v5/pkg/query_context"
	"github.com/miekg/dns"
)

func TestXWRTISPAccept(t *testing.T) {
	q := new(dns.Msg).SetQuestion("www.cn.test.", dns.TypeA)
	r := new(dns.Msg).SetReply(q)
	r.RecursionAvailable = true
	cname, _ := dns.NewRR("www.cn.test. 10 IN CNAME cdn.test.")
	a, _ := dns.NewRR("cdn.test. 30 IN A 223.5.5.5")
	r.Answer = []dns.RR{cname, a}
	if !validISP(r, q.Question[0], q.Id) {
		t.Fatal("valid answer rejected")
	}
	for i, bad := range []func(*dns.Msg){
		func(x *dns.Msg) { x.Id++ }, func(x *dns.Msg) { x.Truncated = true }, func(x *dns.Msg) { x.Response = false },
		func(x *dns.Msg) { x.Rcode = 2 }, func(x *dns.Msg) { x.Question[0].Name = "other." },
		func(x *dns.Msg) { x.Zero = true }, func(x *dns.Msg) { x.CheckingDisabled = true },
		func(x *dns.Msg) { x.Answer = x.Answer[:1] }, func(x *dns.Msg) { x.Answer[1].Header().Name = "other." },
		func(x *dns.Msg) { x.Answer[1].Header().Ttl = 0 }, func(x *dns.Msg) { x.Answer[0].(*dns.CNAME).Target = "www.cn.test." },
	} {
		x := r.Copy()
		bad(x)
		if validISP(x, q.Question[0], q.Id) {
			t.Fatal(i)
		}
	}
	for _, ip := range []string{"169.254.0.1", "10.0.0.1", "127.0.0.1", "0.0.0.0", "100.64.0.1", "198.18.0.1", "192.168.2.1", "224.0.0.1", "255.255.255.255"} {
		x := r.Copy()
		x.Answer[1].(*dns.A).A = net.ParseIP(ip)
		if validISP(x, q.Question[0], q.Id) {
			t.Fatal(ip)
		}
	}
}
func TestXWRTISPClassify(t *testing.T) {
	set := func(s string) domain.Matcher[struct{}] {
		m := domain.NewSubDomainMatcher[struct{}]()
		if e := m.Add(s, struct{}{}); e != nil {
			t.Fatal(e)
		}
		return m
	}
	s := ispSource{cn: set("cn.test"), proxy: set("proxy.cn.test"), endpoints: set("bootstrap.cn.test")}
	s.exclude = []domain.Matcher[struct{}]{set("explicit.cn.test"), set("blocked.cn.test")}
	for _, n := range []string{"www.cn.test.", "www.proxy.cn.test.", "bootstrap.cn.test.", "unknown.test.", "cn.test.evil.", "explicit.cn.test.", "foo.blocked.cn.test."} {
		c := qc.NewContext(new(dns.Msg).SetQuestion(n, dns.TypeA))
		if s.eligible(c) != (n == "www.cn.test.") {
			t.Fatal(n)
		}
	}
	for _, qtype := range []uint16{dns.TypeAAAA, dns.TypeTXT, dns.TypeHTTPS, dns.TypeANY} {
		if s.eligible(qc.NewContext(new(dns.Msg).SetQuestion("www.cn.test.", qtype))) {
			t.Fatal(qtype)
		}
	}
	q := new(dns.Msg).SetQuestion("www.cn.test.", dns.TypeA).SetEdns0(1232, true)
	if s.eligible(qc.NewContext(q)) {
		t.Fatal("DNSSEC")
	}
	for i, mutate := range []func(*dns.Msg){
		func(x *dns.Msg) { x.CheckingDisabled = true },
		func(x *dns.Msg) { x.AuthenticatedData = true },
		func(x *dns.Msg) { x.RecursionDesired = false },
		func(x *dns.Msg) { x.Question[0].Qclass = dns.ClassCHAOS },
		func(x *dns.Msg) {
			x.SetEdns0(1232, false)
			x.IsEdns0().Option = []dns.EDNS0{&dns.EDNS0_SUBNET{Code: dns.EDNS0SUBNET}}
		},
	} {
		x := new(dns.Msg).SetQuestion("www.cn.test.", dns.TypeA)
		mutate(x)
		if s.eligible(qc.NewContext(x)) {
			t.Fatal("ineligible query", i)
		}
	}
	f := Forward{isp: &s}
	if x, e := f.QuickConfigureExec(""); e != nil || x != &f {
		t.Fatal("lost ISP dispatcher")
	}
}
