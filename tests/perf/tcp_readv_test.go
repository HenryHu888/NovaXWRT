// SPDX-License-Identifier: GPL-3.0-or-later
//go:build linux

package bufio

import (
	"bytes"
	"errors"
	"io"
	"net"
	"os"
	"runtime"
	"testing"
	"time"

	N "github.com/sagernet/sing/common/network"
	"golang.org/x/sys/unix"
)

// Use the same nonblocking TCP sockets and options on both revisions.
// Driving the callback under Control makes EAGAIN deterministic.
func readvPair(t testing.TB, opts N.ReadWaitOptions) (*net.TCPConn, *net.TCPConn, *vectorisedSyscallReadWaiter) {
	t.Helper()
	l, err := net.ListenTCP("tcp4", &net.TCPAddr{IP: net.IPv4(127, 0, 0, 1)})
	if err != nil {
		t.Fatal(err)
	}
	defer l.Close()
	c, err := net.DialTCP("tcp4", nil, l.Addr().(*net.TCPAddr))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { c.Close() })
	s, err := l.AcceptTCP()
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { s.Close() })
	w, ok := createVectorisedSyscallReadWaiter(s)
	if !ok {
		t.Fatal("no TCP readv support")
	}
	w.InitializeReadWaiter(opts)
	return c, s, w
}

func readvPark(t testing.TB, w *vectorisedSyscallReadWaiter) {
	t.Helper()
	var done bool
	if err := w.rawConn.Control(func(fd uintptr) { done = w.readFunc(fd) }); err != nil || done {
		t.Fatal("expected EAGAIN", err, done)
	}
}

func TestXWRTReadvFootprint(t *testing.T) {
	if os.Getenv("XWRT_STORAGE") != "1" {
		t.SkipNow()
	}
	var waiters [128]*vectorisedSyscallReadWaiter
	for i := range waiters {
		_, _, waiters[i] = readvPair(t, N.ReadWaitOptions{BatchSize: DefaultBatchSize, IncreaseBuffer: true})
	}
	var before, after runtime.MemStats
	runtime.GC()
	runtime.GC()
	runtime.ReadMemStats(&before)
	for _, w := range waiters {
		readvPark(t, w)
	}
	runtime.GC()
	runtime.GC()
	runtime.ReadMemStats(&after)
	runtime.KeepAlive(waiters)
	t.Logf("waiters=%d heap_delta_bytes=%d", len(waiters), int64(after.HeapAlloc)-int64(before.HeapAlloc))
}

func TestXWRTReadvResume(t *testing.T) {
	for _, mtu := range []int{0, 512} {
		c, s, w := readvPair(t, N.ReadWaitOptions{BatchSize: 8, FrontHeadroom: 7, RearHeadroom: 9, MTU: mtu, IncreaseBuffer: true})
		empty := func() {
			if len(w.buffers) != 0 {
				t.Fatal("stale batch")
			}
			for i := range w.iovecList {
				if w.iovecList[i].Base != nil {
					t.Fatalf("parked payload at %d", i)
				}
			}
		}
		readvPark(t, w)
		empty()
		s.SetReadDeadline(time.Now().Add(10 * time.Millisecond))
		if _, err := w.WaitReadBuffers(); !errors.Is(err, os.ErrDeadlineExceeded) {
			t.Fatal("deadline", err)
		}
		empty()
		s.SetReadDeadline(time.Now().Add(5 * time.Second))
		for _, size := range []int{1, 4096, 70013, 31} {
			want := bytes.Repeat([]byte{byte(size)}, size)
			if _, err := c.Write(want); err != nil {
				t.Fatal(err)
			}
			var got []byte
			for len(got) < len(want) {
				bs, err := w.WaitReadBuffers()
				if err != nil || len(bs) == 0 || len(bs) > 8 {
					t.Fatal("readv", len(bs), err)
				}
				for _, b := range bs {
					if b.Start() < 7 || b.FreeLen() < 9 {
						t.Fatal("headroom lost")
					}
					got = append(got, b.Bytes()...)
					b.Release()
				}
			}
			if !bytes.Equal(got, want) {
				t.Fatal("corrupt stream")
			}
			readvPark(t, w)
			empty()
		}
		c.CloseWrite()
		if _, err := w.WaitReadBuffers(); !errors.Is(err, io.EOF) {
			t.Fatal("EOF", err)
		}
		empty()
		if !w.readFunc(^uintptr(0)) || w.readErr != unix.EBADF {
			t.Fatal("invalid fd", w.readErr)
		}
		empty()
	}
}

func BenchmarkXWRTReadv(b *testing.B) {
	c, s, w := readvPair(b, N.ReadWaitOptions{BatchSize: DefaultBatchSize, IncreaseBuffer: true})
	defer s.Close()
	defer c.Close()
	const size = 1 << 20
	payload := bytes.Repeat([]byte("q"), size)
	go func() {
		for {
			if _, err := c.Write(payload); err != nil {
				return
			}
		}
	}()
	b.SetBytes(size)
	b.ResetTimer()
	for n := 0; n < b.N*size; {
		bs, err := w.WaitReadBuffers()
		if err != nil {
			b.Fatal(err)
		}
		for _, p := range bs {
			n += p.Len()
			p.Release()
		}
	}
}
