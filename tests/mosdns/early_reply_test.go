// SPDX-License-Identifier: GPL-3.0-or-later
package transport

import (
	"context"
	"encoding/binary"
	"io"
	"net"
	"sync"
	"testing"
	"time"

	"github.com/IrineSistiana/mosdns/v5/pkg/pool"
)

// Block Write's return until the read loop has dispatched the response
// and issued another Read. No scheduler timing or packet loss is involved.
type immediatePeer struct {
	net.Conn
	ready chan struct{}
}

func (c *immediatePeer) Read(b []byte) (int, error) {
	if len(b) != 17 { // The TCP header and payload are read separately.
		c.ready <- struct{}{}
	}
	return c.Conn.Read(b)
}
func (c *immediatePeer) Write(b []byte) (int, error) {
	n, err := c.Conn.Write(b)
	if err == nil {
		select {
		case <-c.ready:
		case <-time.After(time.Second):
			return 0, context.DeadlineExceeded
		}
	}
	return n, err
}

func TestXWRTEarlyReply(t *testing.T) {
	for _, tcp := range []bool{false, true} {
		a, b := net.Pipe()
		peer := &immediatePeer{a, make(chan struct{}, 4)}
		dc := NewDnsConn(TraditionalDnsConnOpts{WithLengthHeader: tcp}, peer)
		<-peer.ready
		go func() {
			size := 17
			if tcp {
				size += 2
			}
			data := make([]byte, size)
			if _, err := io.ReadFull(b, data); err == nil {
				_, _ = b.Write(data)
			}
		}()
		ctx, cancel := context.WithTimeout(context.Background(), 500*time.Millisecond)
		q := []byte{0, 0, 1, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 1}
		binary.BigEndian.PutUint16(q, 4521)
		r, err := dc.exchange(ctx, q)
		cancel()
		dc.Close()
		b.Close()
		if err != nil {
			t.Fatalf("early response, tcp=%v: %v", tcp, err)
		}
		if binary.BigEndian.Uint16(*r) != 4521 || dc.queueLen() != 0 {
			t.Fatal("wrong ID or outstanding query")
		}
		pool.ReleaseBuf(r)
	}
}

func TestXWRTPendingReply(t *testing.T) {
	dc := &TraditionalDnsConn{queue: make(map[uint32]chan *[]byte)}
	id, ch := dc.addQueueC()
	original := pool.GetBuf(17)
	dc.deliver(id, original)
	dc.deliver(id, pool.GetBuf(42))
	if len(ch) != 1 || <-ch != original {
		t.Fatal("response replaced or lost")
	}
	pool.ReleaseBuf(original)
	dc.deliver(id, pool.GetBuf(14))
	dc.deleteQueueC(id)
	if len(ch) != 0 {
		t.Fatal("pending reply retained")
	}
	dc.deliver(id, pool.GetBuf(16))
	for range 500 {
		id, ch := dc.addQueueC()
		var wg sync.WaitGroup
		wg.Add(1)
		go func() { defer wg.Done(); dc.deliver(id, pool.GetBuf(32)) }()
		dc.deleteQueueC(id)
		wg.Wait()
		if len(ch) != 0 {
			t.Fatal("canceled reply retained")
		}
	}
}
