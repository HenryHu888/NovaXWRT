// SPDX-License-Identifier: GPL-3.0-or-later
package xwrt

import (
	"net/netip"
	"os"
	"path/filepath"
	"sync"
	"testing"
	"time"
)

func TestXWRTSlotIsolation(t *testing.T) {
	p := fakePool{dir: t.TempDir()}
	a, b := netip.MustParseAddr("2001:db8:1:2:3:4:5:6"), netip.MustParseAddr("3fff:ffff:fffe:fffd:fffc:fffb:fffa:fff9")
	for _, id := range []uint16{1, 255, 256, 257, 65534} {
		if err := p.publish(fakeAddr(id), a); err != nil {
			t.Fatal(err)
		}
	}
	info, err := os.Stat(filepath.Join(p.dir, "targets"))
	if err != nil || info.Mode().Perm() != 0600 || info.Size() > 1<<20 {
		t.Fatal(info, err)
	}
	for _, id := range []uint16{0, 2, 258, 65535} {
		if _, err := readFakeTarget(p.dir, fakeAddr(id)); err == nil {
			t.Fatal("unused", id)
		}
	}
	ip := fakeAddr(256)
	for _, s := range []string{"::", "::1", "fe80::1", "ff02::1", "::ffff:192.0.2.1", "192.0.2.1", "2001:db8::1%lan"} {
		if p.publish(ip, netip.MustParseAddr(s)) == nil {
			t.Fatal("invalid target", s)
		}
	}
	var group sync.WaitGroup
	group.Add(5)
	for i := range 5 {
		go func() {
			defer group.Done()
			for j := range 128 {
				if i == 0 {
					if err := p.publish(ip, []netip.Addr{a, b}[j%2]); err != nil {
						t.Error(err)
						return
					}
				} else if got, err := readFakeTarget(p.dir, ip); err != nil || (got != a && got != b) {
					t.Error("torn address", got, err)
					return
				}
			}
		}()
	}
	group.Wait()
	p.remove(ip)
	if _, err := readFakeTarget(p.dir, ip); err == nil {
		t.Fatal("removed slot")
	}
	for _, id := range []uint16{1, 255, 257, 65534} {
		if got, err := readFakeTarget(p.dir, fakeAddr(id)); err != nil || got != a {
			t.Fatal("adjacent", id, got, err)
		}
	}
}

func TestXWRTRenewalTimers(t *testing.T) {
	g := &grants{start: time.Now(), pool: fakePool{dir: t.TempDir()}, expiries: make(map[time.Duration]*expiryGroup), until: make(map[endpoint]time.Duration)}
	defer g.close()
	e := endpoint{ip: fakeAddr(1)}
	g.schedule(e, time.Hour)
	first := g.until[e]
	stale := g.expiries[first]
	for i := 1; i < 1000; i++ {
		g.schedule(e, time.Hour+time.Duration(i)*time.Second)
	}
	if len(g.expiries) != 1 || len(g.until) != 1 {
		t.Fatal("retained empty groups", len(g.expiries))
	}
	latest := g.until[e]
	g.expire(first, stale)
	if g.until[e] != latest {
		t.Fatal("stale timer removed live grant")
	}
	g.expire(latest, g.expiries[latest])
	if len(g.until) != 0 || len(g.expiries) != 0 {
		t.Fatal("grant retained")
	}
}
