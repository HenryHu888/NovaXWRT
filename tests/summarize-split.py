#!/usr/bin/env python3
"""Aggregate all attempts from mt-tail split or baseline runs as JSON."""
import collections
import json
import math
from pathlib import Path
import sys

EXPECTED = {"cn-cold": 128, "cn-hot": 128, "proxy-cold": 128, "proxy-hot": 128,
            "cn-burst": 256, "proxy-burst": 256, "split": 512, "same": 256}


def percentiles(values):
    values = sorted(values)
    return {f"p{pct}": round(values[math.ceil(len(values)*pct/100)-1], 3) for pct in (50, 95, 99)}


def summarize(paths):
    revisions, stages, pages = set(), collections.defaultdict(list), collections.defaultdict(list)
    elapsed = collections.Counter()
    metrics = collections.defaultdict(list)
    coalesced, incomplete = [], []
    for path in paths:
        lines = path.read_text().splitlines()
        rev, _, _, mode, hz = lines[0].split()
        revisions.add((rev, mode))
        runs, procs = collections.defaultdict(list), {}
        requests, connections, web_count = 0, 0, 0
        for line in lines:
            fields = line.split()
            if not fields:
                continue
            if fields[0] == "q":
                _, phase, _, _, _, _, start, us, status = fields
                runs[phase].append((int(start), int(us), status))
            elif fields[0] == "web":
                _, name, rc, code, *phases = fields
                category = "cn" if name.endswith(".aliyun.com") else "proxy"
                pages[category].append((int(rc), code, [float(t)*1000 for t in phases]))
                web_count += 1
            elif fields[0] == "proc":
                _, mark, service, ticks, rss, peak = fields
                if mark == "start":
                    procs[service] = int(ticks)
                else:
                    metrics[service].append(dict(cpu_ms=(int(ticks)-procs[service])*1000/int(hz),
                                                 rss_kib=int(rss), peak_kib=int(peak)))
        if ({phase: len(samples) for phase, samples in runs.items()} != EXPECTED or
                web_count != 48 or f"PASS {mode} isolated MT" not in lines):
            incomplete.append(path.name)
        for phase, samples in runs.items():
            stages[phase].extend(samples)
            elapsed[phase] += max(t+delta for t, delta, _ in samples) - min(t for t, _, _ in samples)
        # Only count the measurement window. Outage and certificate probes
        # deliberately open new connections later and do not belong here.
        end = max((start+us for group in runs.values() for start, us, _ in group), default=0)
        same = 0
        for line in lines:
            if line.startswith("up ") and int(line.split()[1]) <= end:
                requests += 1
                same += line.split()[-1].startswith("same-")
            if line.startswith("open ") and int(line.split()[1]) <= end:
                connections += 1
        coalesced.append(dict(same_upstream=same, doh_requests=requests, tls_opens=connections))
    if len(revisions) != 1:
        raise ValueError("Supply one or more logs from a single revision and mode")
    rev, mode = revisions.pop()
    report = dict(revision=rev, mode=mode, trials=len(paths), incomplete=incomplete,
                  dns={}, https={}, resources=metrics, reuse=coalesced)
    for phase, samples in stages.items():
        n = len(samples)
        report["dns"][phase] = dict(n=n, failed=sum(s != "ok" for _, _, s in samples),
                                    timeouts=sum(s == "timeout" for _, _, s in samples),
                                    elapsed_ms=percentiles([us/1000 for _, us, _ in samples]),
                                    qps=round(n*1e6/max(1, elapsed[phase])))
    for category, samples in pages.items():
        # Include all attempts in elapsed time and failure rates. A TCP or
        # TLS phase never reached by a failed request has no phase duration.
        result = dict(n=len(samples), failed=sum(rc != 0 or code != "204" for rc, code, _ in samples),
                      timeouts=sum(rc == 28 for rc, _, _ in samples),
                      elapsed_ms=percentiles([times[-1] for _, _, times in samples]))
        for i, label in enumerate(("dns_ms", "tcp_ms", "tls_ms", "ttfb_ms")):
            vals = [t[i] - (t[i-1] if i in (1, 2) else 0) for _, _, t in samples if t[i] > 0]
            result[label] = dict(n=len(vals), **percentiles(vals)) if vals else dict(n=0)
        report["https"][category] = result
    return report


if __name__ == "__main__":
    report = summarize([Path(p) for p in sys.argv[1:]])
    print(json.dumps(report, indent=2))
    if report["incomplete"] or any(row["failed"] for group in ("dns", "https") for row in report[group].values()):
        raise SystemExit(1)
