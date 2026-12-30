// SPDX-License-Identifier: GPL-3.0-or-later
package cache

import (
	"bytes"
	"net"
	"reflect"
	"testing"
	"time"

	"github.com/IrineSistiana/mosdns/v5/pkg/dnsutils"
	"github.com/miekg/dns"
)

func TestXWRTCompactSnapshot(t *testing.T) {
	for _, typ := range []uint16{dns.TypeA, dns.TypeAAAA} {
		for _, size := range []int{1, 2, 4, 16, 128} {
			for _, flag := range []bool{false, true} {
				r := footprintReply("HoSt.Example.", size, typ)
				r.AuthenticatedData = true
				r.Compress = flag
				if flag && typ == dns.TypeA {
					last := r.Answer[len(r.Answer)-1].(*dns.A)
					last.A = last.A.To16()
				}
				if flag {
					r.SetEdns0(4096, true)
				}
				now := time.Now()
				v := newItem(r, now, now.Add(60*time.Second))
				if v.address == nil {
					t.Fatal("unexpected fallback", typ, size)
				}
				if q, ok := v.question(); !ok || q != r.Question[0] {
					t.Fatal("lost question")
				}
				ref := copyNoOpt(r)
				r.Question[0].Name = "other."
				r.Answer[0].Header().Ttl = 0
				for _, rr := range r.Answer {
					switch a := rr.(type) {
					case *dns.A:
						clear(a.A)
					case *dns.AAAA:
						clear(a.AAAA)
					case *dns.CNAME:
						a.Target = "other."
					}
				}
				for _, delta := range []time.Duration{0, 15 * time.Second, 61 * time.Second} {
					want := cloneReply(ref)
					if delta >= time.Minute {
						want.AuthenticatedData = false
						dnsutils.SetTTL(want, 5)
					} else {
						dnsutils.SubtractTTL(want, uint32(delta/time.Second))
					}
					got, lazy := cachedResponse(v, now.Add(delta), true, 5)
					if got == nil || lazy != (delta >= time.Minute) || got.MsgHdr != want.MsgHdr || got.Compress != want.Compress || !reflect.DeepEqual(got.Answer, want.Answer) || !reflect.DeepEqual(got.Question, want.Question) || len(got.Extra) != 0 {
						t.Fatalf("corrupted answer %v %v", got, want)
					}
					got.Answer[0].Header().Ttl = 0
					got.Question[0].Name = "changed."
					for _, rr := range got.Answer {
						switch a := rr.(type) {
						case *dns.A:
							clear(a.A)
						case *dns.AAAA:
							clear(a.AAAA)
						case *dns.CNAME:
							a.Target = "changed."
						}
					}
				}
				if got, lazy := cachedResponse(v, now.Add(time.Minute), false, 5); got != nil || lazy {
					t.Fatal("stale leak")
				}
			}
		}
	}
}

func TestXWRTKeyedAliases(t *testing.T) {
	for _, typ := range []uint16{dns.TypeA, dns.TypeAAAA} {
		for _, name := range []string{"host.example.", "HoSt.Example."} {
			r := footprintReply(name, 2, typ)
			first := r.Answer[0].(*dns.CNAME)
			second := *first
			first.Target = "MiXeD.invalid."
			second.Hdr.Name = first.Target
			r.Answer = append([]dns.RR{first, &second}, r.Answer[1:]...)
			ref := copyNoOpt(r)
			now := time.Now()
			v := newKeyedItem(scopedKey(r, true), r, now, now.Add(time.Hour))
			if v.address == nil || len(v.address.aliases) != 2 {
				t.Fatal("alias chain missing")
			}
			first.Target, second.Target = "bad.", "other."
			for range 2 {
				got := v.reply()
				if !reflect.DeepEqual(got.Question, ref.Question) || !reflect.DeepEqual(got.Answer, ref.Answer) {
					t.Fatal("changed case or alias chain", got, ref)
				}
				got.Answer[0].(*dns.CNAME).Target = "changed."
			}
			single := footprintReply(name, 1, typ)
			v = newKeyedItem(scopedKey(single, false), single, now, now.Add(time.Hour))
			if v.address == nil || v.address.aliases != nil || v.reply().Question[0].Name != name {
				t.Fatal("plain address retained aliases or changed name")
			}
		}
	}
}

func TestXWRTCompactFallback(t *testing.T) {
	for _, change := range []func(*dns.Msg){
		func(r *dns.Msg) { r.Ns = []dns.RR{&dns.SOA{Hdr: dns.RR_Header{Rrtype: dns.TypeSOA}}} },
		func(r *dns.Msg) { r.Extra = []dns.RR{&dns.A{Hdr: dns.RR_Header{Rrtype: dns.TypeA}}} },
		func(r *dns.Msg) { r.Answer[1].Header().Class = dns.ClassCHAOS },
		func(r *dns.Msg) { r.Answer[2].Header().Name = "other." },
		func(r *dns.Msg) { r.Answer[1].(*dns.A).A = net.IP{1, 2} },
		func(r *dns.Msg) { r.Answer[0], r.Answer[1] = r.Answer[1], r.Answer[0] },
		func(r *dns.Msg) { r.Answer = r.Answer[:1] },
		func(r *dns.Msg) { r.Answer = append(r.Answer, &dns.TXT{Hdr: dns.RR_Header{Rrtype: dns.TypeTXT}}) },
	} {
		r := footprintReply("a.example.", 4, dns.TypeA)
		change(r)
		if compactItem(r) != nil {
			t.Fatal("unexpected compact representation", r)
		}
	}
}

func TestXWRTCompactDump(t *testing.T) {
	c := NewCache(&Args{Size: 512, LazyCacheTTL: 86400}, Opts{})
	defer c.Close()
	q := new(dns.Msg).SetQuestion("roundtrip.example.", dns.TypeAAAA)
	k := scopedKey(q, true)
	r := footprintReply(q.Question[0].Name, 4, dns.TypeAAAA)
	if !saveRespToCache(k, r, c.backend, 86400, nil) {
		t.Fatal("store")
	}
	var b bytes.Buffer
	if n, err := c.writeDump(&b); n != 1 || err != nil {
		t.Fatal(n, err)
	}
	c.Flush()
	if n, err := c.readDump(&b); n != 1 || err != nil {
		t.Fatal(n, err)
	}
	got, _, ok := c.backend.Get(key(k))
	if !ok || got.address == nil {
		t.Fatal("dump lost item")
	}
	// CNAME RDLENGTH on the wire depends on name compression. Compare
	// under identical packing settings after the existing v3 round trip.
	want, e1 := r.Pack()
	have, e2 := got.reply().Pack()
	if e1 != nil || e2 != nil || !bytes.Equal(have, want) {
		t.Fatal("dump changed data", e1, e2, r, got.reply())
	}
}
