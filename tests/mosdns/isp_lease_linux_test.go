package fastforward

import (
	"net/netip"
	"strings"
	"sync"
	"testing"
	"time"
)

func TestXWRTISPLease(t *testing.T) {
	for _, tt := range []struct{ name, links, want string }{
		{"dual", `{"interface":"wan6","up":true,"l3_device":"eth0.6","dns-server":["2408:8888::8","2408:8899::8"]},{"interface":"wan","up":true,"l3_device":"pppoe-wan","inactive":{"dns-server":["223.5.5.5","223.5.5.5","1.12.12.12","8.8.8.8"]}}`, "pppoe-wan/223.5.5.5 pppoe-wan/1.12.12.12 eth0.6/2408:8888::8 eth0.6/2408:8899::8"},
		{"only4", `{"interface":"wan","up":true,"l3_device":"eth0.2","dns-server":["223.5.5.5"]}`, "eth0.2/223.5.5.5"},
		{"only6", `{"interface":"wan6","up":true,"l3_device":"wan","inactive":{"dns-server":["2408:8899::8"]}}`, "wan/2408:8899::8"},
		{"prefer-peer", `{"interface":"wan","up":true,"l3_device":"eth1","dns-server":["8.8.8.8"],"inactive":{"dns-server":["223.5.5.5"]}}`, "eth1/223.5.5.5"},
		{"down", `{"interface":"wan","up":false,"l3_device":"wan","dns-server":["223.5.5.5"]}`, ""},
		{"wrong-link", `{"interface":"vpn","up":true,"l3_device":"tun0","dns-server":["223.5.5.5"]}`, ""},
		{"loopback", `{"interface":"wan6","up":true,"l3_device":"lo","dns-server":["2408:8899::8"]}`, ""},
		{"invalid-device", `{"interface":"wan6","up":true,"l3_device":"wan;bad","dns-server":["2408:8899::8"]}`, ""},
		{"bad-v6", `{"interface":"wan6","up":true,"l3_device":"wan","dns-server":["::1","::ffff:8.8.8.8","fe80::1","fd12::1","2001:db8::3","2408:8888::8%eth0","3fff:0:2::1","223.5.5.5"]}`, ""},
		{"bad-v4", `{"interface":"wan","up":true,"l3_device":"wan","dns-server":["0.0.0.0","127.0.0.1","10.1.2.3","192.0.2.1","100.64.1.1","::ffff:8.8.8.8","2408:8899::8","8.8.8.8:53"]}`, ""},
		{"empty", `{"interface":"wan","up":true,"l3_device":"wan","dns-server":[]}`, ""},
		{"one-invalid", `{"interface":"wan","up":false,"l3_device":"eth0.2","dns-server":["223.5.5.5"]},{"interface":"wan6","up":true,"l3_device":"wan","dns-server":["2408:8899::8"]}`, "wan/2408:8899::8"},
	} {
		t.Run(tt.name, func(t *testing.T) {
			paths, e := parseWAN([]byte(`{"interface":[` + tt.links + `]}`))
			var got []string
			for _, w := range paths {
				got = append(got, w.device+"/"+w.ip.String())
			}
			if (e != nil) != (tt.want == "") || strings.Join(got, " ") != tt.want {
				t.Fatalf("got %v, %v", got, e)
			}
		})
	}
	if _, e := parseWAN([]byte("{")); e == nil {
		t.Fatal("malformed snapshot")
	}
}

func testWAN() []wanLease {
	return []wanLease{
		{netip.MustParseAddr("223.5.5.5"), "eth1"},
		{netip.MustParseAddr("2408:8888::8"), "pppoe-wan"},
	}
}

func TestXWRTISPRules(t *testing.T) {
	const reject = `udp dport 53 counter packets 0 bytes 0 jump reject_to_wan comment "!fw4: Reject-Router-WAN-DNS-53" # handle 110`
	const rule4 = `meta skuid 0 meta mark 0x58440000 oifname . ip daddr @xwrt_k_dns4 udp dport 53 counter accept comment "XWRT-K-WAN-DNS4" # handle 1816`
	const rule6 = `meta skuid 0 meta mark 0x58440000 oifname . ip6 daddr @xwrt_k_dns udp dport 53 counter accept comment "XWRT-K-WAN-DNS" # handle 1817`
	both := reject + "\n" + rule4 + "\n" + rule6 + "\nother # handle 12"
	paths := testWAN()
	batch := func(chain string, paths []wanLease) string {
		t.Helper()
		b, err := leaseBatch(chain, paths)
		if err != nil {
			t.Fatal(err)
		}
		return b
	}
	b := batch(reject, paths)
	for _, match := range []string{`"eth1" . 223.5.5.5 timeout 45s`, `"pppoe-wan" . 2408:8888::8 timeout 45s`, "type ifname . ipv4_addr", "type ifname . ipv6_addr", "oifname . ip6 daddr @xwrt_k_dns udp dport 53", "oifname . ip daddr @xwrt_k_dns4 udp dport 53"} {
		if !strings.Contains(b, match) {
			t.Fatal(b)
		}
	}
	if strings.Count(b, "meta skuid 0 meta mark 0x58440000") != 2 {
		t.Fatal(b)
	}
	if b = batch(both, paths); strings.Count(b, "flush set") != 2 || strings.Contains(b, "rule ") {
		t.Fatal(b)
	}
	if b = batch(reject+"\n"+rule6, paths); strings.Count(b, "insert rule") != 1 || !strings.Contains(b, "ip daddr @xwrt_k_dns4") {
		t.Fatal(b)
	}
	if b = batch(both, paths[:1]); !strings.Contains(b, "handle 1817") || strings.Contains(b, "handle 1816") || strings.Contains(b, "2408:") {
		t.Fatal(b)
	}
	if b = batch(both, paths[1:]); !strings.Contains(b, "handle 1816") || strings.Contains(b, "handle 1817") || strings.Contains(b, "223.5.") {
		t.Fatal(b)
	}
	if b = batch(both, nil); strings.Count(b, "delete rule") != 2 || strings.Count(b, "delete set") != 2 || strings.Contains(b, "handle 12") {
		t.Fatal(b)
	}
	for _, bad := range []string{"", rule6, strings.Replace(reject, "udp", "tcp", 1), both + "\n" + rule4} {
		if _, err := leaseBatch(bad, paths); err == nil {
			t.Fatal("unsafe chain", bad)
		}
	}
}

func TestXWRTISPSelection(t *testing.T) {
	var m wanManager
	paths := testWAN()
	now := time.Now()
	m.install(paths, now.Add(40*time.Second))
	if m.preferred(now) != 4 {
		t.Fatal("cold start")
	}
	run := func(n int, v4, v6 time.Duration) (int, int) {
		a, b := 0, 0
		for i := 0; i < n; i++ {
			p := m.pick(now)
			if p == nil {
				t.Fatal("unexpected exhaustion")
			}
			d := v4
			if p.ip.Is4() {
				a++
			} else {
				b++
				d = v6
			}
			now = now.Add(d)
			if !m.finish(p, now, d, true, false) {
				t.Fatal("lost reply")
			}
		}
		return a, b
	}
	if a, b := run(64, 6*time.Millisecond, 5500*time.Microsecond); a < 55 || b < 3 || m.preferred(now) != 4 {
		t.Fatal("close tie", a, b)
	}
	run(64, 24*time.Millisecond, 5*time.Millisecond)
	if m.preferred(now) != 6 {
		t.Fatal("did not switch to faster IPv6")
	}
	m.install(paths, now.Add(40*time.Second))
	if m.preferred(now) != 6 {
		t.Fatal("lost samples on refresh")
	}
	run(96, 4*time.Millisecond, 25*time.Millisecond)
	if m.preferred(now) != 4 {
		t.Fatal("did not recover IPv4")
	}
	old := m.pick(now)
	paths[0].device = "eth2"
	m.install(paths, now.Add(40*time.Second))
	if m.finish(old, now, time.Millisecond, true, false) {
		t.Fatal("accepted a withdrawn interface")
	}
	fresh := m.pick(now)
	if fresh.device != "eth2" {
		t.Fatal("new link was not sampled")
	}
	m.install(nil, time.Time{})
	if m.finish(fresh, now, time.Millisecond, true, false) || m.preferred(now) != 0 {
		t.Fatal("late reply")
	}
}
func TestXWRTISPCooldown(t *testing.T) {
	var m wanManager
	now := time.Now()
	m.install(testWAN(), now.Add(40*time.Second))
	p := m.pick(now)
	if p == nil || !p.ip.Is4() {
		t.Fatal("expected IPv4")
	}
	m.finish(p, now, time.Millisecond, false, true)
	if m.preferred(now) != 4 {
		t.Fatal("caller cancellation penalized resolver")
	}
	p = m.pick(now)
	m.finish(p, now, 60*time.Millisecond, false, false)
	if m.preferred(now) != 6 {
		t.Fatal("failed primary preferred")
	}
	p = m.pick(now)
	m.finish(p, now, 60*time.Millisecond, false, false)
	if m.pick(now) != nil || m.preferred(now) != 0 {
		t.Fatal("failed paths not cooling")
	}
	now = now.Add(3 * time.Second)
	p = m.pick(now)
	if p == nil || !p.ip.Is4() {
		t.Fatal("recovery")
	}
	m.finish(p, now, time.Millisecond, false, false)
	if m.preferred(now.Add(4*time.Second)) != 6 {
		t.Fatal("repeated failure backoff")
	}
	if m.pick(now.Add(40*time.Second)) != nil {
		t.Fatal("expired lease")
	}
}
func TestXWRTISPConcurrentRefresh(t *testing.T) {
	var m wanManager
	paths := testWAN()
	expiry := time.Now().Add(time.Minute)
	m.install(paths, expiry)
	var wg sync.WaitGroup
	for i := 0; i < 12; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			for j := 0; j < 256; j++ {
				p := m.pick(time.Now())
				if p != nil {
					m.finish(p, time.Now(), time.Millisecond, true, false)
				}
				m.preferred(time.Now())
			}
		}()
	}
	for i := 0; i < 64; i++ {
		m.install(paths[i%2:], expiry)
	}
	wg.Wait()
	if m.preferred(time.Now()) != 6 {
		t.Fatal("withdrawn IPv4 resurrected")
	}
}
