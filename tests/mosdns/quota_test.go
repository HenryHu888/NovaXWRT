// SPDX-License-Identifier: GPL-3.0-or-later
package concurrent_map

import (
	"sync"
	"testing"
	"time"
)

// Keep every shard populated but deliberately send several thousand keys
// to a single shard. Integer keys 0..size-1 would hide early eviction.
func TestXWRTExpiringCapacity(t *testing.T) {
	const size = 16384
	early := time.Now().Add(time.Minute)
	late := early.Add(time.Hour)
	deadline := func(v time.Time) time.Time { return v }
	key := func(i int) cacheKey {
		if i < MapShardSize {
			return cacheKey(i)
		}
		return cacheKey(i * MapShardSize)
	}
	a := NewExpiringMap[cacheKey](size, deadline)
	b := NewExpiringMap[cacheKey](size, deadline)
	fill := func() {
		t.Helper()
		for i := range size {
			a.Set(key(i), early)
			a.Set(key(i), late)
		}
		if a.Len() != size {
			t.Fatal("unused or excess cache slots", a.Len())
		}
		for i := range size {
			if v, ok := a.Get(key(i)); !ok || !v.Equal(late) {
				t.Fatal("unexpected replacement", i)
			}
		}
	}
	for i := range size {
		b.Set(cacheKey(i), late)
	}
	fill()
	a.Del(key(90))
	a.Del(key(90))
	a.TestAndSet(key(91), func(time.Time, bool) (time.Time, bool, bool) {
		return time.Time{}, false, true
	})
	if err := a.RangeDo(func(k cacheKey, _ time.Time) (time.Time, bool, bool, error) {
		return early, k == key(92), k == key(93), nil
	}); err != nil {
		t.Fatal(err)
	}
	a.Expire(early.Add(time.Nanosecond))
	if a.Len() != size-4 {
		t.Fatal("deletion or expiry", a.Len())
	}
	fill()
	for i := range 128 {
		a.Set(key(size+i), late)
		a.TestAndSet(cacheKey(i+MapShardSize), func(time.Time, bool) (time.Time, bool, bool) {
			return late, true, false
		})
	}
	if a.Len() != size {
		t.Fatal("growth past capacity", a.Len())
	}
	a.Flush()
	fill()
	a.Expire(late.Add(time.Second))
	fill()
	for i := range size {
		if v, ok := b.Get(cacheKey(i)); !ok || !v.Equal(late) {
			t.Fatal("another cache lost a record", i)
		}
	}
}

func TestXWRTConcurrentExpiringCapacity(t *testing.T) {
	const size = 513
	m := NewExpiringMap[cacheKey](size, func(v time.Time) time.Time { return v })
	now := time.Now()
	var wg sync.WaitGroup
	for i := range 8 {
		wg.Go(func() {
			for j := range 2000 {
				k := cacheKey((j*11 + i) % 1024)
				switch {
				case i == 0 && j%512 == 0:
					m.Flush()
				case i == 1 && j%64 == 0:
					m.Expire(now)
				case i == 2:
					m.Del(k)
				case j%4 == 0:
					m.Set(k, now.Add(-time.Hour))
				default:
					m.Set(k, now.Add(time.Hour))
					m.Get(k)
				}
			}
		})
	}
	wg.Wait()
	if m.Len() > size {
		t.Fatal("overflow", m.Len())
	}
	// Refill without flushing first so a leaked slot cannot be hidden.
	for i := range 4 * size {
		m.Set(cacheKey(i), now)
	}
	if m.Len() != size {
		t.Fatal("lost or duplicated slots", m.Len())
	}
}
