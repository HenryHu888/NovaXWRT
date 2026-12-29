// SPDX-License-Identifier: GPL-3.0-or-later
//go:build linux

package bufio

import (
	"bytes"
	"net"
	"testing"
	"time"

	"github.com/sagernet/sing/common/buf"
	M "github.com/sagernet/sing/common/metadata"
	N "github.com/sagernet/sing/common/network"
)

func testSocket(t *testing.T) *net.UDPConn {
	t.Helper()
	c, err := net.ListenUDP("udp4", &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1)})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { c.Close() })
	if err = c.SetDeadline(time.Now().Add(5 * time.Second)); err != nil {
		t.Fatal(err)
	}
	return c
}

func TestXWRTDatagrams(t *testing.T) {
	for _, kind := range []string{"single", "batch", "connected"} {
		t.Run(kind, func(t *testing.T) {
			peer := testSocket(t)
			dest := M.SocksaddrFromNet(peer.LocalAddr()).Unwrap()
			var reader *net.UDPConn
			var read func() (*buf.Buffer, M.Socksaddr, error)
			opts := N.ReadWaitOptions{BatchSize: 64, FrontHeadroom: 17, RearHeadroom: 22}
			switch kind {
			case "single":
				reader = testSocket(t)
				waiter, ok := createSyscallPacketReadWaiter(reader)
				if !ok || waiter.InitializeReadWaiter(opts) {
					t.Fatal("single read")
				}
				read = waiter.WaitReadPacket
			case "batch":
				reader = testSocket(t)
				waiter, ok := createSyscallPacketBatchReadWaiter(reader)
				if !ok || waiter.InitializeReadWaiter(opts) {
					t.Fatal("batch read")
				}
				read = func() (*buf.Buffer, M.Socksaddr, error) {
					bs, addrs, err := waiter.WaitReadPackets()
					if err != nil || len(bs) != 1 || len(addrs) != 1 {
						t.Fatal(len(bs), len(addrs), err)
					}
					return bs[0], addrs[0], err
				}
			case "connected":
				var err error
				reader, err = net.DialUDP("udp4", nil, peer.LocalAddr().(*net.UDPAddr))
				if err != nil {
					t.Fatal(err)
				}
				defer reader.Close()
				reader.SetDeadline(time.Now().Add(5 * time.Second))
				waiter, ok := createSyscallConnectedPacketBatchReadWaiter(reader, dest)
				if !ok || waiter.InitializeReadWaiter(opts) {
					t.Fatal("connected read")
				}
				read = func() (*buf.Buffer, M.Socksaddr, error) {
					bs, addr, err := waiter.WaitReadConnectedPackets()
					if err != nil || len(bs) != 1 {
						t.Fatal(len(bs), err)
					}
					return bs[0], addr, err
				}
			}
			for i, n := range []int{0, 1, 1200, 16383, 16384, 16385, 30000, 65507, 0} {
				data := bytes.Repeat([]byte{byte(i + 1)}, n)
				if _, err := peer.WriteTo(data, reader.LocalAddr()); err != nil {
					t.Fatal(err)
				}
				b, from, err := read()
				if err != nil || from != dest || b.Start() < 17 || b.FreeLen() < 22 || !bytes.Equal(b.Bytes(), data) {
					t.Fatal(n, err, from)
				}
				// Hold results across subsequent reads to detect aliasing.
				defer func() {
					if !bytes.Equal(b.Bytes(), data) {
						t.Error("aliased", n)
					}
					b.Release()
				}()
			}
		})
	}
}

func TestXWRTBatchBurst(t *testing.T) {
	peer, reader := testSocket(t), testSocket(t)
	r, ok := createSyscallPacketBatchReadWaiter(reader)
	if !ok {
		t.Fatal("missing syscall waiter")
	}
	r.InitializeReadWaiter(N.ReadWaitOptions{BatchSize: 64})
	w := r.(*syscallPacketBatchReadWaiter)
	for i := range 128 {
		if _, err := peer.WriteTo([]byte{byte(i)}, reader.LocalAddr()); err != nil {
			t.Fatal(err)
		}
	}
	var total, largest int
	for total < 128 {
		buffers, dests, err := r.WaitReadPackets()
		if err != nil || len(buffers) == 0 || len(buffers) > 64 || len(dests) != len(buffers) {
			t.Fatal(total, err)
		}
		largest = max(largest, len(buffers))
		for _, b := range buffers {
			if !bytes.Equal(b.Bytes(), []byte{byte(total)}) {
				t.Fatal("lost order", total)
			}
			b.Release()
			total++
		}
	}
	if total != 128 || largest != 64 {
		t.Fatal("batch capacity", total, largest)
	}
	if err := w.rawConn.Control(func(fd uintptr) {
		if w.readFunc(fd) || len(w.buffers) != 0 || len(w.destinations) != 0 {
			t.Error("retained a batch during EAGAIN")
		}
	}); err != nil {
		t.Fatal(err)
	}
	reader.SetReadDeadline(time.Now().Add(-time.Second))
	if _, _, err := r.WaitReadPackets(); err == nil {
		t.Fatal("deadline ignored")
	}
	reader.Close()
	if _, _, err := r.WaitReadPackets(); err == nil {
		t.Fatal("close ignored")
	}
}
