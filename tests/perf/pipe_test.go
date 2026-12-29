// SPDX-License-Identifier: GPL-3.0-or-later
// Copy into the patched sing-anytls pipe package, then run from sing-box.
package pipe

import (
	"bytes"
	"errors"
	"io"
	"os"
	"sync"
	"testing"
	"time"

	"github.com/sagernet/sing/common/buf"
)

func payload(n int, value byte) *buf.Buffer {
	b := buf.NewSize(n)
	copy(b.Extend(n), bytes.Repeat([]byte{value}, n))
	return b
}

func TestXWRTTransfer(t *testing.T) {
	for _, n := range []int{1, 1536, 16384, 32768, 65535} {
		for _, prefix := range []int{0, n / 2} {
			r, w := Pipe()
			b := payload(n, 0x53)
			start := &b.Bytes()[prefix]
			done := make(chan error)
			go func() { done <- w.WriteBuffer(b) }()
			if prefix > 0 {
				tmp := make([]byte, prefix)
				if n, err := r.Read(tmp); err != nil || n != prefix || !bytes.Equal(tmp, bytes.Repeat([]byte{0x53}, prefix)) {
					t.Fatal(n, err)
				}
			}
			got, err := r.ReadFrame()
			if err != nil || got != b || got.Len() != n-prefix || &got.Bytes()[0] != start {
				t.Fatal("handoff", n, prefix, err)
			}
			if err = <-done; err != nil {
				t.Fatal(err)
			}
			// Sender is done but has not recycled the transferred storage.
			if !bytes.Equal(got.Bytes(), bytes.Repeat([]byte{0x53}, n-prefix)) {
				t.Fatal("early release")
			}
			got.Release()
			w.Close()
			if _, err = r.ReadFrame(); !errors.Is(err, io.EOF) {
				t.Fatal(err)
			}
		}
	}
}

func TestXWRTBorrowedAndOrdinary(t *testing.T) {
	r, w := Pipe()
	input := bytes.Repeat([]byte{0x45}, 3500)
	done := make(chan error, 1)
	go func() {
		n, err := w.Write(input)
		if err == nil && n != len(input) {
			err = io.ErrShortWrite
		}
		clear(input)
		done <- err
	}()
	b, err := r.ReadFrame()
	if err != nil || <-done != nil || !bytes.Equal(b.Bytes(), bytes.Repeat([]byte{0x45}, 3500)) {
		t.Fatal("borrowed data aliased")
	}
	b.Release()
	owned := payload(65535, 0xff)
	go func() { done <- w.WriteBuffer(owned) }()
	out := make([]byte, 65535)
	for i := 0; i < len(out); i += 127 {
		if _, err := io.ReadFull(r, out[i:min(i+127, len(out))]); err != nil {
			t.Fatal(err)
		}
	}
	if <-done != nil || owned.Len() != 0 || !bytes.Equal(out, bytes.Repeat([]byte{255}, 65535)) {
		t.Fatal("ordinary stream")
	}
}

func TestXWRTCloseDeadline(t *testing.T) {
	r, w := Pipe()
	r.SetReadDeadline(time.Now().Add(-time.Second))
	if _, err := r.ReadFrame(); !errors.Is(err, os.ErrDeadlineExceeded) {
		t.Fatal(err)
	}
	r.SetReadDeadline(time.Time{})
	w.SetWriteDeadline(time.Now().Add(-time.Second))
	b := payload(2048, 42)
	if err := w.WriteBuffer(b); !errors.Is(err, os.ErrDeadlineExceeded) || b.Len() != 0 {
		t.Fatal(err)
	}
	w.SetWriteDeadline(time.Time{})
	b = payload(2048, 42)
	done := make(chan error, 1)
	go func() { done <- w.WriteBuffer(b) }()
	var part [1]byte
	if _, err := r.Read(part[:]); err != nil {
		t.Fatal(err)
	}
	r.Close()
	if err := <-done; !errors.Is(err, io.ErrClosedPipe) || b.Len() != 0 {
		t.Fatal(err)
	}
}

func TestXWRTConcurrentHandoff(t *testing.T) {
	r, w := Pipe()
	const flows = 32
	var group sync.WaitGroup
	group.Add(flows)
	for i := range flows {
		go func() {
			defer group.Done()
			if err := w.WriteBuffer(payload(65535, byte(i))); err != nil {
				t.Error(err)
			}
		}()
	}
	var seen [flows]bool
	for range flows {
		b, err := r.ReadFrame()
		if err != nil || b.Len() != 65535 {
			t.Fatal(err)
		}
		id := b.Byte(0)
		if seen[id] || !bytes.Equal(b.Bytes(), bytes.Repeat([]byte{id}, 65535)) {
			t.Fatal(id)
		}
		seen[id] = true
		b.Release()
	}
	group.Wait()
}
