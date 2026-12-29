// SPDX-License-Identifier: GPL-3.0-or-later
package cache

import (
	"sync"
	"testing"
	"time"
)

type expiryKey uint64

func (k expiryKey) Sum() uint64 { return uint64(k) }

func TestXWRTExpiry(t *testing.T) {
	c := New[expiryKey, int](Opts{Size: 16384, CleanerInterval: time.Hour})
	defer c.Close()
	start := time.Now()
	late := start.Add(3 * time.Hour)
	early := start.Add(time.Hour)
	c.Store(0, 1, late)
	c.Store(64, 2, late.Round(0))
	c.gc(early)
	if !c.Refresh(0, func(v int) bool { return v == 1 }, 3, early) {
		t.Fatal("refresh")
	}
	c.Store(128, 4, early.Round(0))
	c.gc(early)
	if c.Len() != 3 {
		t.Fatal("cleaned at or before deadline")
	}
	c.gc(early.Add(time.Nanosecond))
	if c.Len() != 1 {
		t.Fatal(c.Len())
	}
	if v, _, ok := c.Get(64); !ok || v != 2 {
		t.Fatal("lost live entry")
	}
	c.Store(0, 1, early)
	c.Store(0, 2, late)
	c.gc(early.Add(time.Second))
	if c.Len() != 2 {
		t.Fatal("lost replacement")
	}
	c.gc(late.Add(time.Second))
	if c.Len() != 0 {
		t.Fatal("missed later expiry")
	}
	c.Store(0, 1, late)
	c.Flush()
	c.Store(0, 2, early)
	c.gc(early.Add(time.Second))
	if c.Len() != 0 {
		t.Fatal("stale minimum after flush")
	}
}

func TestXWRTConcurrentCleaner(t *testing.T) {
	c := New[expiryKey, int](Opts{Size: 512, CleanerInterval: time.Hour})
	defer c.Close()
	var workers sync.WaitGroup
	now := time.Now()
	for i := range 8 {
		workers.Add(1)
		go func() {
			defer workers.Done()
			for j := range 1500 {
				k := expiryKey((i*53 + j) % 1024)
				switch i {
				case 0:
					c.gc(now.Add(time.Minute))
				case 1:
					c.Refresh(k, func(int) bool { return true }, 1, now.Add(time.Second))
				case 2:
					c.Get(k)
				default:
					c.Store(k, j, now.Add(time.Hour))
				}
			}
		}()
	}
	workers.Wait()
	c.gc(now.Add(2 * time.Hour))
	if c.Len() != 0 {
		t.Fatal("missed expiry after concurrent store")
	}
}

func BenchmarkXWRTCacheMaintenance(b *testing.B) {
	var caches [2]*Cache[expiryKey, int]
	now := time.Now()
	for i := range caches {
		c := New[expiryKey, int](Opts{Size: 16384, CleanerInterval: time.Hour})
		defer c.Close()
		caches[i] = c
		for key := range 16384 {
			c.Store(expiryKey(key), key, now.Add(24*time.Hour))
		}
		if c.Len() != 16384 {
			b.Fatal("capacity")
		}
	}
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		for _, c := range caches {
			c.gc(now)
		}
	}
}
