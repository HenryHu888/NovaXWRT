#!/usr/bin/env bash
# Materialize the reviewed upstream commits in a *fresh* pinned checkout.
# No alterations to its remotes, persistent configuration or other repositories.
set -euo pipefail
project="$(cd "$(dirname "$0")/.." && pwd)"
tree="$(realpath "${1:?new Vantage checkout required}")"
base="$(awk '$1 == "vantage" { print $3 }' "$project/scripts/sources.lock")"
tip="$(cat "$project/upstream/vantage.rev")"
test -n "$base" && test -n "$tip"
[[ "$(git -C "$tree" rev-parse HEAD)" == "$base" ]] || { echo "Wrong Vantage revision" >&2; exit 1; }
[[ -z "$(git -C "$tree" status --porcelain)" ]] || { echo "Use a clean Vantage checkout" >&2; exit 1; }
git -C "$tree" -c user.name='Vantage Contributors' -c user.email=vantage@example.invalid \
	-c commit.gpgsign=false am --quiet --committer-date-is-author-date \
	< "$project/upstream/vantage.mbox"
[[ "$(git -C "$tree" rev-parse HEAD)" == "$tip" ]] || { echo "Unexpected Vantage tip" >&2; exit 1; }
