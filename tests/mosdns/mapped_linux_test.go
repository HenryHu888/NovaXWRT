// SPDX-License-Identifier: GPL-3.0-or-later
//go:build linux

package domain_set

import (
	"bytes"
	"os"
	"path/filepath"
	"runtime"
	"sync"
	"testing"
	"time"
)

func TestXWRTMutableList(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "chnlist")
	if err := os.WriteFile(path, []byte("example.org\n"), 0600); err != nil {
		t.Fatal(err)
	}
	if data, release := mapList(path); data != nil || release != nil {
		t.Fatal("writable file was mapped")
	}
	group, err := loadOne(path)
	if err != nil {
		t.Fatal(err)
	}
	if err = os.Truncate(path, 0); err != nil {
		t.Fatal(err)
	}
	if _, ok := group.Match("sub.example.org."); !ok {
		t.Fatal("a later write changed the loaded list")
	}
}

// Set XWRT_ROM_RULES to the directory on a mounted release SquashFS.
// Exercise the real symlink, concurrent reads across replacement, and cleanup.
func TestXWRTMappedList(t *testing.T) {
	dir := os.Getenv("XWRT_ROM_RULES")
	if dir == "" {
		t.Skip("requires the factory SquashFS")
	}
	const name = "gfwlist"
	source := filepath.Join(dir, name)
	link := filepath.Join(t.TempDir(), name)
	if err := os.Symlink(source, link); err != nil {
		t.Fatal(err)
	}
	raw, err := os.ReadFile(source)
	if err != nil {
		t.Fatal(err)
	}
	query := "sub." + string(bytes.Fields(raw)[0]) + "."
	count := func() int {
		maps, err := os.ReadFile("/proc/self/maps")
		if err != nil {
			t.Fatal(err)
		}
		return bytes.Count(maps, []byte(source+"\n"))
	}
	before := count()
	func() {
		var ds DomainSet
		first, err := loadOne(link)
		if err != nil {
			t.Fatal(err)
		}
		ds.mg.Store(first)
		if count() <= before {
			t.Fatal("factory file was copied")
		}
		var wg sync.WaitGroup
		defer wg.Wait()
		for range 4 {
			wg.Go(func() {
				for range 10000 {
					if _, ok := ds.Match(query); !ok {
						t.Error("lost match during reload")
						return
					}
				}
			})
		}
		for range 12 {
			m, err := loadOne(link)
			if err != nil {
				t.Fatal(err)
			}
			ds.mg.Store(m)
			runtime.GC()
		}
		if _, ok := first.Match(query); !ok {
			t.Fatal("previous generation unavailable")
		}
	}()
	for range 100 {
		runtime.GC()
		if count() <= before {
			return
		}
		time.Sleep(10 * time.Millisecond)
	}
	t.Fatal("retired list mappings still active")
}
