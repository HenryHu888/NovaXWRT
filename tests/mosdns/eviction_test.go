package concurrent_map

import (
	"sync"
	"testing"
)

type cacheKey int

func (k cacheKey) Sum() uint64 { return uint64(k) }

func TestXWRTCapacity(t *testing.T) {
	for _, size := range []int{1, 17, 63, 64, 65, 127, 1024} {
		m := NewMapCache[cacheKey, int](size)
		for i := range size {
			m.Set(cacheKey(i), i)
		}
		for i := range size {
			m.Set(cacheKey(i), i+1)
		}
		for i := range size {
			if v, ok := m.Get(cacheKey(i)); !ok || v != i+1 {
				t.Fatalf("capacity %d: replacement displaced key %d", size, i)
			}
		}
		for i := size; i < 3*size; i++ {
			m.TestAndSet(cacheKey(i), func(int, bool) (int, bool, bool) {
				return i, true, false
			})
		}
		if n := m.Len(); n != size {
			t.Fatalf("capacity %d: got %d entries after conditional inserts", size, n)
		}
		m.Flush()
		if m.Len() != 0 {
			t.Fatal("flush left live entries")
		}
	}
}

func TestXWRTScanAndTurnover(t *testing.T) {
	m := NewMapCache[cacheKey, int](8 * MapShardSize)
	key := func(i int) cacheKey { return cacheKey(i * MapShardSize) }
	for i := range 7 {
		m.Set(key(i), i)
		m.Get(key(i))
	}
	for i := 7; i < 100; i++ {
		m.Set(key(i), i)
	}
	if m.Len() != 8 {
		t.Fatal("shard changed size during scan")
	}
	m.RangeDo(func(k cacheKey, v int) (int, bool, bool, error) {
		if k != key(v) || v >= 7 && v != 99 {
			t.Fatalf("one-off lookup displaced a reused record: %d", v)
		}
		return 0, false, false, nil
	})
	// A repeated miss means the new set also needs room.
	m.Set(key(98), 98)
	for _, i := range []int{98, 99} {
		if v, ok := m.Get(key(i)); !ok || v != i {
			t.Fatalf("new working set lost key %d", i)
		}
	}
}

func TestXWRTConcurrentEviction(t *testing.T) {
	const size = 512
	m := NewMapCache[cacheKey, cacheKey](size)
	var wg sync.WaitGroup
	for worker := range 8 {
		wg.Go(func() {
			for i := range 2048 {
				k := cacheKey((i + worker*37) % (size * 2))
				m.Set(k, k)
				if v, ok := m.Get(k); ok && v != k {
					t.Errorf("key %d returned value for %d", k, v)
					return
				}
				if i%16 == 0 {
					m.Del(k)
				}
			}
		})
	}
	wg.Wait()
	if n := m.Len(); n > size {
		t.Fatalf("capacity %d: got %d entries", size, n)
	}
}
