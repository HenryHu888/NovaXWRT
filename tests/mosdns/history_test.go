// SPDX-License-Identifier: GPL-3.0-or-later
package sequence

import (
	"context"
	"testing"

	"github.com/IrineSistiana/mosdns/v5/pkg/query_context"
	"github.com/miekg/dns"
)

func TestXWRTRuleHistory(t *testing.T) {
	old := ruleHistory.Swap(false)
	defer ruleHistory.Store(old)
	f := ExecutableFunc(func(context.Context, *query_context.Context) error { return nil })
	for _, n := range []int{0, 2} {
		q := query_context.NewContext(new(dns.Msg).SetQuestion("history.example.", dns.TypeA))
		w := NewChainWalker([]*ChainNode{
			{E: f, RuleExec: "$cache", RuleMatches: []string{"qname example."}},
			{E: f, RuleExec: "accept"},
		}, nil)
		if err := w.ExecNext(context.Background(), q); err != nil {
			t.Fatal(err)
		}
		if len(q.RuleHits) != n {
			t.Fatal(q.RuleHits)
		}
		if n > 0 && (q.RuleHits[0].Exec != "$cache" || q.RuleHits[1].Exec != "accept") {
			t.Fatal(q.RuleHits)
		}
		EnableRuleHistory()
	}
}
