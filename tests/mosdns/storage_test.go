// SPDX-License-Identifier: GPL-3.0-or-later
package xwrt

import (
	"net/netip"
	"os"
	"syscall"
	"testing"
	"time"
)

// This test also runs unchanged on R2. Set TMPDIR to a private tmpfs and
// XWRT_STORAGE=1 to measure allocated data blocks independently of the
// persistent reservation journal and kernel inode/dentry overhead.
func TestXWRTSlotUsage(t *testing.T) {
	if os.Getenv("XWRT_STORAGE") != "1" {
		t.SkipNow()
	}
	p := fakePool{dir: t.TempDir()}
	var fs syscall.Statfs_t
	if syscall.Statfs(p.dir, &fs) != nil || fs.Type != 0x01021994 {
		t.Fatal("requires tmpfs")
	}
	const n = 16384
	target := netip.MustParseAddr("2001:db8::1")
	start := time.Now()
	for i := range n {
		if err := p.publish(fakeAddr(uint16(i+1)), target); err != nil {
			t.Fatal(err)
		}
	}
	elapsed := time.Since(start)
	names, err := os.ReadDir(p.dir)
	if err != nil {
		t.Fatal(err)
	}
	var bytes int64
	for _, file := range names {
		info, err := file.Info()
		if err != nil {
			t.Fatal(err)
		}
		bytes += info.Sys().(*syscall.Stat_t).Blocks * 512
	}
	t.Logf("active=%d files=%d tmpfs_bytes=%d write_time=%v", n, len(names), bytes, elapsed)
}
