package upstream

import (
	"context"
	"crypto/tls"
	"errors"
	"net"
	"slices"
	"testing"
)

func TestXWRTDoHIPv6Fallback(t *testing.T) {
	opt := Opt{ShareDoH: true, DialAddr: "223.5.5.5:443", DialFallback6: []string{"[2400:3200::1]:443", "[2400:3200:baba::1]:443"}}
	for _, success := range []int{0, 1, 2, 3} {
		var attempts []string
		connect := func(ctx context.Context, target string) (net.Conn, error) {
			if _, ok := ctx.Deadline(); !ok {
				t.Fatal("unbounded dial")
			}
			attempts = append(attempts, target)
			if len(attempts) == success+1 {
				return nil, nil
			}
			return nil, errors.New("no route")
		}
		primary := func(ctx context.Context) (net.Conn, error) { return connect(ctx, opt.DialAddr) }
		fallback := func(ctx context.Context, network, target string) (net.Conn, error) {
			if network != "tcp6" {
				t.Fatal("unexpected network", network)
			}
			return connect(ctx, target)
		}
		dial, err := withIPv6Fallback(primary, fallback, opt)
		if err != nil {
			t.Fatal(err)
		}
		_, err = dial(context.Background())
		want := append([]string{opt.DialAddr}, opt.DialFallback6...)[:min(success+1, 3)]
		if !slices.Equal(attempts, want) || (err != nil) != (success == 3) {
			t.Fatal(attempts, err)
		}
		attempts = nil
		ctx, cancel := context.WithCancel(context.Background())
		cancel()
		_, _ = dial(ctx)
		if len(attempts) > 1 {
			t.Fatal("continued after cancellation")
		}
	}
	for _, bad := range []func(*Opt){
		func(o *Opt) { o.Socks5 = "127.0.0.1:1070" },
		func(o *Opt) { o.TLSConfig = &tls.Config{InsecureSkipVerify: true} },
		func(o *Opt) { o.ShareDoH = false },
		func(o *Opt) { o.DialAddr = "dns.example:443" },
		func(o *Opt) { o.DialFallback6 = []string{"example.com:443"} },
		func(o *Opt) { o.DialFallback6 = []string{"[::1]:443"} },
		func(o *Opt) { o.DialFallback6 = []string{"[::ffff:223.5.5.5]:443"} },
		func(o *Opt) { o.DialFallback6 = []string{"[2400:3200::1]:53"} },
		func(o *Opt) { o.DialFallback6 = []string{"[2400:3200::1%eth0]:443"} },
		func(o *Opt) { o.DialFallback6 = append(o.DialFallback6, "[2400:3200::1]:443") },
	} {
		x := opt
		bad(&x)
		if _, err := withIPv6Fallback(nil, nil, x); err == nil {
			t.Fatal("invalid direct fallback accepted", x.DialFallback6)
		}
	}
}
