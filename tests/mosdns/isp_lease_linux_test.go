package fastforward

import (
	"strings"
	"testing"
	"time"
)

func TestXWRTISPLease(t *testing.T) {
	prev := ""
	for i, x := range []struct {
		json string
		want string
	}{
		{`{"up":true,"l3_device":"pppoe-wan","inactive":{"dns-server":["2408:8888::8","2408:8899::8"]}}`, "2408:8888::8"},
		{`{"up":true,"l3_device":"eth0.2","dns-server":["2408:8899::8"]}`, "2408:8899::8"},
		{`{"up":false,"l3_device":"eth0.2","dns-server":["2408:8899::8"]}`, ""},
		{`{"up":true,"l3_device":"lo","dns-server":["2408:8899::8"]}`, ""},
		{`{"up":true,"l3_device":"wan;bad","dns-server":["2408:8899::8"]}`, ""},
		{`{"up":true,"l3_device":"wan","dns-server":["::1","::ffff:8.8.8.8","fe80::1","fd12::1","2001:db8::3","223.5.5.5"]}`, ""},
		{`{"up":true,"l3_device":"wan","dns-server":[]}`, ""},
	} {
		w, e := parseWAN([]byte(x.json))
		if x.want == "" {
			if e == nil {
				t.Fatal("unexpected resolver", i)
			}
			continue
		}
		if e != nil || w.ip.String() != x.want {
			t.Fatal(i, w, e)
		}
		b := leaseBatch(w, i == 0)
		if !strings.Contains(b, x.want) || !strings.Contains(b, w.device) || !strings.Contains(b, "timeout 45s") || !strings.Contains(b, "flush set") || (prev != "" && strings.Contains(b, prev)) {
			t.Fatal(b)
		}
		if (i == 0) != strings.Contains(b, "insert rule") {
			t.Fatal(b)
		}
		prev = x.want
		var m wanManager
		w.until = time.Now().Add(-time.Second)
		m.current.Store(&w)
		if m.active() != nil {
			t.Fatal("expired lease")
		}
	}
}
func TestXWRTISPHandles(t *testing.T) {
	x := managedHandles("other # handle 4\nmeta skuid 0 meta mark 0x58440000 oifname . ip6 daddr @xwrt_k_dns udp dport 53 counter packets 0 bytes 0 accept comment \"XWRT-K-WAN-DNS\" # handle 1817\n")
	if len(x) != 1 || x[0] != "1817" {
		t.Fatal(x)
	}
}
