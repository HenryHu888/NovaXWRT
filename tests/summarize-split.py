#!/usr/bin/env python3
"""Aggregate all attempts from mt-tail split or baseline runs as JSON."""

import collections
import json
import math
import sys
from pathlib import Path

EXPECTED = {
    "cn-cold": 128,
    "cn-hot": 128,
    "proxy-cold": 128,
    "proxy-hot": 128,
    "cn-burst": 256,
    "proxy-burst": 256,
    "split": 512,
    "same": 256,
}
SERVICES = {"mosdns", "sing-box", "dnsmasq", "chinadns-ng"}


def percentiles(values):
    values = sorted(values)
    return {f"p{pct}": round(values[math.ceil(len(values) * pct / 100) - 1], 3) for pct in (50, 95, 99)}


def summarize(paths):
    revisions, stages, pages = set(), collections.defaultdict(list), collections.defaultdict(list)
    elapsed = collections.Counter()
    metrics = collections.defaultdict(list)
    coalesced, incomplete = [], []
    for path in paths:
        lines = path.read_text().splitlines()
        rev, _, _, mode, hz = lines[0].split()
        revisions.add((rev, mode))
        runs, procs, measured = collections.defaultdict(list), {}, set()
        questions, seen, hosts = set(), set(), set()
        web_count = collections.Counter()
        events = []
        for line in lines:
            fields = line.split()
            if not fields:
                continue
            if fields[0] == "q":
                _, phase, _, sample, _, name, start, us, status = fields
                runs[phase].append((int(start), int(us), status))
                seen.add((phase, sample))
                questions.add(name)
            elif fields[0] == "web":
                _, name, rc, code, *phases = fields
                category = "cn" if name.endswith(".aliyun.com") else "proxy"
                pages[category].append((int(rc), code, [float(t) * 1000 for t in phases]))
                web_count[category] += 1
                hosts.add(name)
            elif fields[0] in ("up", "open"):
                events.append((fields[0], int(fields[1]), fields[-1]))
            elif fields[0] == "proc":
                _, mark, service, ticks, rss, peak = fields
                if mark == "start":
                    procs[service] = int(ticks)
                else:
                    measured.add(service)
                    metrics[service].append(
                        {
                            "cpu_ms": (int(ticks) - procs.pop(service)) * 1000 / int(hz),
                            "rss_kib": int(rss),
                            "peak_kib": int(peak),
                        }
                    )
        for phase, samples in runs.items():
            stages[phase].extend(samples)
            elapsed[phase] += max(t + delta for t, delta, _ in samples) - min(t for t, _, _ in samples)
        # Exclude the initial route checks and the later fault probes.
        begin = min((start for group in runs.values() for start, _, _ in group), default=0)
        end = max((start + us for group in runs.values() for start, us, _ in group), default=0)
        upstream = [name for event, t, name in events if event == "up" and begin <= t <= end]
        connections = sum(event == "open" and begin <= t <= end for event, t, _ in events)
        same = sum(name.startswith("same-") for name in upstream)
        coalesced.append({"same_upstream": same, "doh_requests": len(upstream), "tls_opens": connections})
        if (
            {phase: len(samples) for phase, samples in runs.items()} != EXPECTED
            or len(seen) != sum(EXPECTED.values())
            or not questions.issubset(upstream)
            or web_count != {"cn": 24, "proxy": 24}
            or len(hosts) != 48
            or procs
            or measured != SERVICES
            or f"PASS {mode} isolated MT" not in lines
        ):
            incomplete.append(path.name)
    if len(revisions) != 1:
        raise ValueError("Supply one or more logs from a single revision and mode")
    rev, mode = revisions.pop()
    report = {
        "revision": rev,
        "mode": mode,
        "trials": len(paths),
        "incomplete": incomplete,
        "dns": {},
        "https": {},
        "resources": metrics,
        "reuse": coalesced,
    }
    for phase, samples in stages.items():
        n = len(samples)
        report["dns"][phase] = {
            "n": n,
            "failed": sum(s != "ok" for _, _, s in samples),
            "timeouts": sum(s == "timeout" for _, _, s in samples),
            "elapsed_ms": percentiles([us / 1000 for _, us, _ in samples]),
            "qps": round(n * 1e6 / max(1, elapsed[phase])),
        }
    for category, samples in pages.items():
        # Include all attempts in elapsed time and failure rates. A TCP or
        # TLS phase never reached by a failed request has no phase duration.
        result = {
            "n": len(samples),
            "failed": sum(rc != 0 or code != "204" for rc, code, _ in samples),
            "timeouts": sum(rc == 28 for rc, _, _ in samples),
            "elapsed_ms": percentiles([times[-1] for _, _, times in samples]),
        }
        for i, label in enumerate(("dns_ms", "tcp_ms", "tls_ms", "ttfb_ms")):
            vals = [t[i] - (t[i - 1] if i in (1, 2) else 0) for _, _, t in samples if t[i] > 0]
            result[label] = dict(n=len(vals), **percentiles(vals)) if vals else {"n": 0}
        report["https"][category] = result
    return report


if __name__ == "__main__":
    report = summarize([Path(p) for p in sys.argv[1:]])
    print(json.dumps(report, indent=2))
    if report["incomplete"] or any(
        row["failed"] for group in ("dns", "https") for row in report[group].values()
    ):
        raise SystemExit(1)
