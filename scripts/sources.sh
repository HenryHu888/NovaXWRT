#!/usr/bin/env bash
# Populate a new, empty build directory. Never fetch over a previous checkout.
set -euo pipefail
scripts="$(dirname "$(realpath "$0")")"
lock="$scripts/sources.lock"
dest="${1:?new build directory required}"
mkdir -p "$dest"
cd "$dest"
test ! -e src && test ! -e ext || { echo "Use an empty build directory" >&2; exit 1; }
while read -r name url commit; do
	case "$name" in
		base) tree=src ;;
		passwall|passwall-packages) tree="ext/$name" ;;
		mosdns) tree=ext/luci-app-mosdns ;;
		*) tree="src/feeds/$name" ;;
	esac
	git init -q "$tree"
	git -C "$tree" remote add origin "$url"
	git -C "$tree" fetch -q --depth=1 origin "$commit"
	git -C "$tree" checkout --detach -q FETCH_HEAD
	test "$(git -C "$tree" rev-parse HEAD)" = "$commit"
done < "$lock"
"$scripts/vantage-source.sh" src/feeds/vantage
"$scripts/proxy-source.sh" src ext
cd src
cp feeds.conf.default feeds.conf
printf '\n' >> feeds.conf
# Index the already checked out, revision-locked Vantage feed alongside LuCI.
awk '$1 == "vantage" { print "src-git", $1, $2 "^" $3 }' "$lock" >> feeds.conf
./scripts/feeds update -i
./scripts/feeds install -a
