// SPDX-License-Identifier: GPL-3.0-or-later
//go:build linux

package bufio

import (
	N "github.com/sagernet/sing/common/network"
	"net"
	"os"
	"runtime"
	"testing"
)

// Run the identical test on the pinned version and the patched module.
// The connected-socket and generic-reader paths are measured separately.
func TestXWRTBatchFootprint(t *testing.T) {
	if os.Getenv("XWRT_STORAGE") != "1" {
		t.SkipNow()
	}
	const count = 128
	sockets := make([]*net.UDPConn, count)
	for i := range sockets {
		c, err := net.ListenUDP("udp4", &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1)})
		if err != nil {
			t.Fatal(err)
		}
		sockets[i] = c
		defer c.Close()
	}
	var before, after runtime.MemStats
	runtime.GC()
	runtime.GC()
	runtime.ReadMemStats(&before)
	var waiters [count]N.PacketBatchReadWaiter
	for i, c := range sockets {
		w, ok := createSyscallPacketBatchReadWaiter(c)
		if !ok {
			t.Fatal(i)
		}
		w.InitializeReadWaiter(N.ReadWaitOptions{BatchSize: 64})
		r := w.(*syscallPacketBatchReadWaiter)
		if err := r.rawConn.Control(func(fd uintptr) {
			if r.readFunc(fd) {
				t.Fatal("expected EAGAIN")
			}
		}); err != nil {
			t.Fatal(err)
		}
		waiters[i] = w
	}
	runtime.GC()
	runtime.GC()
	runtime.ReadMemStats(&after)
	runtime.KeepAlive(waiters)
	t.Logf("batch_waiters=%d heap_delta_bytes=%d heap_objects_delta=%d", count, int64(after.HeapAlloc)-int64(before.HeapAlloc), int64(after.HeapObjects)-int64(before.HeapObjects))
}
