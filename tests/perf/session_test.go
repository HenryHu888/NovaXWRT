// SPDX-License-Identifier: GPL-3.0-or-later
package session

import (
	"bytes"
	"encoding/binary"
	"errors"
	"io"
	"net"
	"os"
	"testing"
	"time"

	"github.com/sagernet/sing/common/buf"
	N "github.com/sagernet/sing/common/network"
)

func TestXWRTFrameWait(t *testing.T) {
	s := newStream(55, &Session{})
	w, ok := s.CreateReadWaiter()
	if !ok || !w.InitializeReadWaiter(N.ReadWaitOptions{MTU: 1400}) {
		t.Fatal("MTU fallback")
	}
	for _, headroom := range []int{0, 7, 256} {
		opt := N.ReadWaitOptions{FrontHeadroom: headroom, RearHeadroom: headroom}
		if w.InitializeReadWaiter(opt) {
			t.Fatal("waiter")
		}
		b := buf.NewSize(65535)
		copy(b.Extend(65535), bytes.Repeat([]byte{0x47}, 65535))
		done := make(chan error, 1)
		go func() { done <- s.pipeW.WriteBuffer(b) }()
		f, err := w.WaitReadBuffer()
		if err != nil || <-done != nil || f.Start() < headroom || f.FreeLen() < headroom || !bytes.Equal(f.Bytes(), bytes.Repeat([]byte{0x47}, 65535)) {
			t.Fatal("frame", err)
		}
		f.Release()
	}
	s.SetReadDeadline(time.Now().Add(-time.Second))
	if _, err := w.WaitReadBuffer(); !errors.Is(err, os.ErrDeadlineExceeded) {
		t.Fatal(err)
	}
	s.SetReadDeadline(time.Time{})
	go s.closeLocally()
	if _, err := w.WaitReadBuffer(); !errors.Is(err, net.ErrClosed) {
		t.Fatal(err)
	}
}

func TestXWRTFrameWrite(t *testing.T) {
	for _, n := range []int{1, 1500, 32768, 65535, 65536, 110000} {
		for _, room := range []int{-1, 0, 7, 40} {
			a, b := net.Pipe()
			s := newStream(99, &Session{conn: a})
			input := bytes.Repeat([]byte("abcdefghijklmnopqrstuvwxyz"), n/26+1)[:n]
			done := make(chan error, 1)
			go func() {
				if room < 0 {
					written, err := s.Write(input)
					if written != n && err == nil {
						err = io.ErrShortWrite
					}
					done <- err
					return
				}
				out := buf.NewSize(n + room)
				out.Resize(room, 0)
				out.Write(input)
				done <- s.WriteBuffer(out)
			}()
			b.SetReadDeadline(time.Now().Add(time.Second))
			var result []byte
			for len(result) < n {
				var h [7]byte
				if _, err := io.ReadFull(b, h[:]); err != nil {
					t.Fatal(n, err)
				}
				if h[0] != cmdPSH || binary.BigEndian.Uint32(h[1:5]) != 99 {
					t.Fatal(h)
				}
				packet := make([]byte, binary.BigEndian.Uint16(h[5:7]))
				if len(packet) == 0 {
					t.Fatal("length wrapped")
				}
				if _, err := io.ReadFull(b, packet); err != nil {
					t.Fatal(n, err)
				}
				result = append(result, packet...)
			}
			if err := <-done; err != nil || !bytes.Equal(result, input) {
				t.Fatal(n, err)
			}
			s.SetWriteDeadline(time.Now().Add(-time.Second))
			if !errors.Is(s.WriteBuffer(buf.NewSize(32)), os.ErrDeadlineExceeded) {
				t.Fatal("deadline ignored")
			}
			a.Close()
			b.Close()
		}
	}
}

// The remote can reply on a reused session before Write returns. Observe
// the demultiplexer at the first point the peer can see the stream ID.
type onSYN struct {
	net.Conn
	session *Session
	found   *Stream
}

func (c *onSYN) Write(p []byte) (int, error) {
	if len(p) >= 7 && p[0] == cmdSYN {
		sid := binary.BigEndian.Uint32(p[1:5])
		c.session.streamLock.RLock()
		c.found = c.session.streams[sid]
		c.session.streamLock.RUnlock()
	}
	return len(p), nil
}

func TestXWRTImmediatePeer(t *testing.T) {
	a, b := net.Pipe()
	defer b.Close()
	conn := &onSYN{Conn: a}
	s := NewClientSession(conn, nil, nil)
	defer s.Close()
	conn.session = s
	s.sendPadding = false
	stream, err := s.OpenStream()
	if err != nil || conn.found != stream || stream == nil {
		t.Fatal("peer response can precede stream registration", err)
	}
	stream.Close()
	if len(s.streams) != 0 {
		t.Fatal("stream retained")
	}
}

func TestXWRTCloseHook(t *testing.T) {
	a, b := net.Pipe()
	conn := &onSYN{Conn: a}
	s := NewClientSession(conn, nil, nil)
	conn.session = s
	s.sendPadding = false
	calls := make(chan struct{}, 2)
	stream, err := s.openStream(func() {
		calls <- struct{}{}
	})
	if err != nil || conn.found != stream {
		t.Fatal(err)
	}
	released := make(chan struct{})
	go func() { stream.Close(); close(released) }()
	s.Close()
	<-released
	if len(calls) != 1 || len(s.streams) != 0 {
		t.Fatal("pool hook", len(calls))
	}
	b.Close()
}

func TestXWRTSYNFailure(t *testing.T) {
	a, b := net.Pipe()
	b.Close()
	s := NewClientSession(a, nil, nil)
	s.sendPadding = false
	closed := false
	if _, err := s.openStream(func() { closed = true }); err == nil || !closed || len(s.streams) != 0 || !s.IsClosed() {
		t.Fatal("failed open leaked a stream", err)
	}
}
