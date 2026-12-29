// SPDX-License-Identifier: GPL-3.0-or-later
package pool

import (
	"bytes"
	"encoding/binary"
	"fmt"
	"github.com/miekg/dns"
	"strings"
	"testing"
)

func poolFixture(records int, compress bool) *dns.Msg {
	q := new(dns.Msg).SetQuestion("fixture.example.", dns.TypeTXT)
	m := new(dns.Msg).SetReply(q)
	m.Compress = compress
	for i := 0; i < records; i++ {
		m.Answer = append(m.Answer, &dns.TXT{Hdr: dns.RR_Header{Name: q.Question[0].Name, Rrtype: dns.TypeTXT, Class: dns.ClassINET, Ttl: 300}, Txt: []string{fmt.Sprintf("%d", i), strings.Repeat("t", 160)}})
	}
	return m
}

func TestXWRTPack(t *testing.T) {
	for _, compress := range []bool{false, true} {
		for _, n := range []int{0, 1, 2, 9, 10, 11, 23, 101, 280} {
			m := poolFixture(n, compress)
			want, err := m.Pack()
			if err != nil {
				t.Fatal(err)
			}
			udp, err := PackBuffer(m)
			if err != nil {
				t.Fatal(err)
			}
			tcp, err := PackTCPBuffer(m)
			if err != nil {
				t.Fatal(err)
			}
			if !bytes.Equal(*udp, want) || !bytes.Equal((*tcp)[2:], want) || int(binary.BigEndian.Uint16(*tcp)) != len(want) {
				t.Fatalf("wire mismatch: count=%d compress=%t", n, compress)
			}
			(*udp)[0] ^= 0xff
			if !bytes.Equal((*tcp)[2:], want) {
				t.Fatal("shared buffer")
			}
			ReleaseBuf(udp)
			ReleaseBuf(tcp)
		}
	}
	if _, err := PackTCPBuffer(poolFixture(500, false)); err == nil {
		t.Fatal("oversized TCP accepted")
	}
	invalid := poolFixture(1, true)
	invalid.Question[0].Name = strings.Repeat("a", 64) + "."
	if _, err := PackBuffer(invalid); err == nil {
		t.Fatal("bad name accepted")
	}
}

func BenchmarkXWRTPack(b *testing.B) {
	m := poolFixture(1, false)
	for _, fn := range []struct {
		name string
		pack func(*dns.Msg) (*[]byte, error)
	}{{"udp", PackBuffer}, {"tcp", PackTCPBuffer}} {
		b.Run(fn.name, func(b *testing.B) {
			for b.Loop() {
				v, err := fn.pack(m)
				if err != nil {
					b.Fatal(err)
				}
				ReleaseBuf(v)
			}
		})
	}
}
