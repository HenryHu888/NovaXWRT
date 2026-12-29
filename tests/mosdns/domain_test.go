// SPDX-License-Identifier: GPL-3.0-or-later
package domain_set

import (
	"bytes"
	"fmt"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"

	"github.com/IrineSistiana/mosdns/v5/pkg/matcher/domain"
)

func reference(t testing.TB, data []byte) *domain.MixMatcher[struct{}] {
	t.Helper()
	m := domain.NewDomainMixMatcher()
	if err := domain.LoadFromTextReader[struct{}](m, bytes.NewReader(data), nil); err != nil {
		t.Fatal(err)
	}
	return m
}

func compareMatch(t *testing.T, a, b domain.Matcher[struct{}], name string) {
	t.Helper()
	_, x := a.Match(name)
	_, y := b.Match(name)
	if x != y {
		t.Fatalf("query %q: source=%t, index=%t", name, x, y)
	}
}

func TestXWRTDomainIndex(t *testing.T) {
	for _, data := range []string{
		"example.org\nsub.example.org\na-b.example\n_foo\ncn\nexample.org",
		"1\n2\n3\n4\n5\n6\n7\n8\n9\n",
		"a.b\n", "a",
	} {
		m, simple := reference(t, []byte(data)), plainSuffixes([]byte(data))
		if simple == nil {
			t.Fatal("not indexed", data)
		}
		for _, name := range []string{"EXAMPLE.ORG.", "..example.org", "test.example.org..", "example.org...", ".cn", ".", "", "a-b.Example.", "notexample.org", "x.a.b.c", "x.example.org.cn", "1", "1.", "s.3", "_foo", "s._foo.", "bad.another.org", "foo.CN", "xn--abc.example.", "日本.example.org."} {
			compareMatch(t, m, simple, name)
		}
	}
	// Exercise probe wraparound and duplicates under independent table seeds.
	var records []string
	for i := 0; i < 2000; i++ {
		records = append(records, fmt.Sprintf("r-%04d.xwrt.invalid", i))
	}
	data := []byte(strings.Join(records, "\n"))
	ref := reference(t, data)
	for k := 0; k < 5; k++ {
		s := plainSuffixes(data)
		for _, name := range records {
			for _, q := range []string{name, "w." + name + ".", "v" + name, name + ".other"} {
				compareMatch(t, ref, s, q)
			}
		}
	}
}

func TestXWRTDomainFallback(t *testing.T) {
	path := filepath.Join(t.TempDir(), "domains")
	for _, data := range []string{"", ".\n", "full:example.org\n", "keyword:ple\n", "regexp:^example[.]org$\n", "# ignored\nExample.org.\r\n", "\n", "domain:example.org\n  # tag\n", "weird..tld\n", "域名.测试\n", "example.org\n\n", ".a.cn\n", strings.Repeat("x", 254) + "\n"} {
		if plainSuffixes([]byte(data)) != nil {
			t.Fatal("expected fallback", data)
		}
		// NewDomainSet only attaches nonempty matchers, including on reload.
		var ref MatcherGroup
		if old := reference(t, []byte(data)); old.Len() > 0 {
			ref = append(ref, old)
		}
		if err := os.WriteFile(path, []byte(data), 0600); err != nil {
			t.Fatal(err)
		}
		m, err := loadOne(path)
		if err != nil {
			t.Fatal(err)
		}
		for _, q := range []string{"example.org", "1.example.org.", "EXAMPLE.ORG.", "weird..tld", "x.a.cn", "域名.测试.", "foo"} {
			compareMatch(t, ref, *m, q)
		}
	}
	for _, data := range []string{"garbage:example.org\n", "bad rule\n", "regexp:[\n"} {
		if err := os.WriteFile(path, []byte(data), 0600); err != nil {
			t.Fatal(err)
		}
		if _, err := loadOne(path); err == nil {
			t.Fatal("invalid rule accepted", data)
		}
	}
}

func TestXWRTDistribution(t *testing.T) {
	root := os.Getenv("XWRT_RULES")
	if root == "" {
		t.Skip("set XWRT_RULES to the verified PassWall rule directory")
	}
	for _, file := range []string{"chnlist", "gfwlist"} {
		data, err := os.ReadFile(filepath.Join(root, file))
		if err != nil {
			t.Fatal(err)
		}
		m := reference(t, data)
		index := plainSuffixes(data)
		if index == nil {
			t.Fatal("unexpected fallback", file)
		}
		count := 0
		for _, name := range strings.Fields(string(data)) {
			for _, q := range []string{name, "svc." + strings.ToUpper(name) + ".", "not" + name, name + ".test.invalid"} {
				compareMatch(t, m, index, q)
				count++
			}
		}
		t.Log(file, "matched identically", count)
	}
}

func BenchmarkXWRTDomain(b *testing.B) {
	root := os.Getenv("XWRT_RULES")
	if root == "" {
		b.Skip("set XWRT_RULES for the full distribution")
	}
	path := filepath.Join(root, "chnlist")
	data, err := os.ReadFile(path)
	if err != nil {
		b.Fatal(err)
	}
	names := strings.Fields(string(data))
	queries := make([]string, 0, len(names)*2)
	for _, n := range names {
		queries = append(queries, "www."+n+".", "miss."+n+".invalid.")
	}
	for _, kind := range []string{"reference", "index"} {
		build := func() domain.Matcher[struct{}] {
			buf, err := os.ReadFile(path)
			if err != nil {
				b.Fatal(err)
			}
			if kind == "reference" {
				return reference(b, buf)
			}
			return plainSuffixes(buf)
		}
		b.Run(kind+"/build", func(b *testing.B) {
			b.ReportAllocs()
			for b.Loop() {
				runtime.KeepAlive(build())
			}
		})
		b.Run(kind+"/lookup", func(b *testing.B) {
			m := build()
			i := 0
			b.ReportAllocs()
			for b.Loop() {
				_, ok := m.Match(queries[i])
				if ok != (i%2 == 0) {
					b.Fatal(queries[i])
				}
				i = (i + 1) % len(queries)
			}
		})
	}
}
