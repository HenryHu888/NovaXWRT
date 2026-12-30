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

// Mixed PSH boundaries must be invisible to the address, length and
// payload reads of UoT. A remote FIN must not discard a delivered suffix.
func TestXWRTPacketStream(t *testing.T) {
	s := newStream(7, &Session{})
	c := ForPackets(s)
	frames := [][]byte{{0}, {4, 1, 2}, {3, 4, 0, 3, 5, 6, 7}}
	done := make(chan error, 1)
	go func() {
		for _, part := range frames {
			b := buf.NewSize(len(part))
			copy(b.Extend(len(part)), part)
			if err := s.pipeW.WriteBuffer(b); err != nil {
				done <- err
				return
			}
		}
		s.closeLocally()
		done <- nil
	}()
	read := func(want ...byte) {
		t.Helper()
		out := make([]byte, len(want))
		if _, err := io.ReadFull(c, out); err != nil || !bytes.Equal(out, want) {
			t.Fatal(out, err)
		}
	}
	read(0, 4)
	read(1, 2)
	if err := c.SetReadDeadline(time.Now().Add(-time.Second)); err != nil {
		t.Fatal(err)
	}
	if _, err := c.Read(make([]byte, 1)); !errors.Is(err, os.ErrDeadlineExceeded) {
		t.Fatal(err)
	}
	c.SetReadDeadline(time.Time{})
	read(3, 4)
	if err := <-done; err != nil {
		t.Fatal(err)
	}
	read(0, 3)
	read(5, 6, 7)
	if _, err := c.Read(make([]byte, 1)); !errors.Is(err, net.ErrClosed) {
		t.Fatal(err)
	}
	c.Close()
}

func TestXWRTPacketClose(t *testing.T) {
	for _, partial := range []bool{true, false} {
		a, b := net.Pipe()
		conn := &onSYN{Conn: a}
		sess := NewClientSession(conn, nil, nil)
		conn.session = sess
		sess.sendPadding = false
		s, err := sess.OpenStream()
		if err != nil {
			t.Fatal(err)
		}
		c := ForPackets(s).(*PacketStream)
		done := make(chan error, 1)
		if partial {
			frame := buf.NewSize(500)
			frame.Extend(500)
			go func() { done <- s.pipeW.WriteBuffer(frame) }()
			if _, err = c.Read(make([]byte, 1)); err != nil {
				t.Fatal(err)
			}
			if <-done != nil || c.rest == nil {
				t.Fatal("missing remainder")
			}
		} else {
			go func() { _, err := c.Read(make([]byte, 2)); done <- err }()
		}
		c.Close()
		if !partial {
			select {
			case err := <-done:
				if err == nil {
					t.Fatal("read after close")
				}
			case <-time.After(time.Second):
				t.Fatal("read hung")
			}
		}
		if c.rest != nil {
			t.Fatal("frame retained after close")
		}
		sess.Close()
		b.Close()
	}
}
