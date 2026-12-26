package upstream

import (
	"net"
	"net/netip"
	"sync"
	"sync/atomic"
	"testing"
)

type testUplink struct {
	net.Conn
	local  net.TCPAddr
	closed atomic.Int32
}

func (c *testUplink) LocalAddr() net.Addr { return &c.local }
func (c *testUplink) Close() error {
	c.closed.Add(1)
	return nil
}

func TestXWRTDoHUplink(t *testing.T) {
	for _, address := range []string{"192.0.2.33", "2001:db8::1"} {
		ip := netip.MustParseAddr(address)
		var sockets [32]*testUplink
		var closing sync.WaitGroup
		for i := range sockets {
			sockets[i] = &testUplink{local: net.TCPAddr{IP: net.ParseIP(address)}}
			conn := trackDoH(sockets[i])
			t.Cleanup(func() {
				if _, ok := directDoH.Load(conn); ok {
					t.Error("retired socket still tracked")
				}
			})
			if i%2 == 0 {
				closing.Add(1)
				go func() {
					defer closing.Done()
					conn.Close()
				}()
			}
		}
		other := &testUplink{local: net.TCPAddr{IP: net.ParseIP("198.51.100.42")}}
		control := trackDoH(other)
		retireSource(ip)
		closing.Wait()
		retireSource(ip)
		for _, c := range sockets {
			if c.closed.Load() != 1 {
				t.Fatalf("closed %s socket %d times", address, c.closed.Load())
			}
		}
		if other.closed.Load() != 0 {
			t.Fatal("closed a different uplink")
		}
		control.Close()
	}
	local := &testUplink{local: net.TCPAddr{IP: net.ParseIP("127.0.0.1")}}
	if trackDoH(local) != local {
		t.Fatal("tracked loopback")
	}
}
