#!/usr/bin/env bash
# Build a single commit in an isolated Linux workspace.
set -euo pipefail
project="$(cd "$(dirname "$0")/.." && pwd)"
target=${1:?Usage: scripts/build.sh mt3600be|x86_64 NEW_DIRECTORY}
case "$target" in mt3600be|x86_64) ;; *) exit 2 ;; esac
dir=${2:?new directory required}
[[ "$(uname -s)" = Linux ]] || { echo "Use a Linux build host" >&2; exit 2; }

if [[ $# == 2 ]]; then
	rev=$(git -C "$project" rev-parse --verify 'HEAD^{commit}')
	export XWRT_RELEASE_TAG=${XWRT_RELEASE_TAG:-$(git -C "$project" tag --points-at "$rev" --list 'v????.??.??-r*')}
	mkdir -p "$(dirname "$dir")"
	mkdir "$dir"
	dir=$(realpath "$dir")
	mkdir "$dir/custom"
	git -C "$project" archive "$rev" | tar -xf - -C "$dir/custom"
	exec "$dir/custom/scripts/build.sh" "$target" "$dir" "$rev"
fi

[[ $# == 3 && "$3" =~ ^[0-9a-f]{40}$ ]] || exit 2
rev=$3
work=$(realpath "$dir")
[[ "$project" == "$work/custom" ]]
if [[ -n "${XWRT_RELEASE_TAG:-}" ]]; then
	[[ "$XWRT_RELEASE_TAG" =~ ^v[0-9]{4}\.[0-9]{2}\.[0-9]{2}-r[1-9][0-9]{0,5}$ ]] ||
		{ echo "Expected a single XWRT tag vYYYY.MM.DD-rN" >&2; exit 2; }
	[[ -s "$project/packages/luci-app-xwrt-ota/root/usr/share/xwrt-ota/release.pub" ]] ||
		{ echo "Missing XWRT OTA public key. See packages/luci-app-xwrt-ota/README.md" >&2; exit 2; }
fi
jobs=${JOBS:-$(nproc)}
[[ "$jobs" =~ ^[1-9][0-9]{0,2}$ ]] || exit 2
# The remote wrapper also accepts TARGET. Do not leak it to package makefiles.
unset TARGET JOBS
flags=()
if [[ -n "${XWRT_CACHE_DIR:-}" ]]; then
	mkdir -p "$XWRT_CACHE_DIR/$target"
	cache=$(realpath "$XWRT_CACHE_DIR/$target")
	[[ "$cache" =~ ^/[-a-zA-Z0-9_./+]+$ ]] || exit 2
	exec 8>"$cache/.build.lock"
	flock 8
	flags+=("CONFIG_DOWNLOAD_FOLDER=$cache/dl" "CONFIG_CCACHE_DIR=$cache/ccache"
		"CONFIG_GOLANG_BUILD_CACHE_DIR=$cache/go-build")
fi
if [[ -n "${GOROOT_BOOTSTRAP:-}" ]]; then
	bootstrap=$(realpath "$GOROOT_BOOTSTRAP")
	[[ "$bootstrap" =~ ^/[-a-zA-Z0-9_./+]+$ && -x "$bootstrap/bin/go" ]] || exit 2
	version=$(GOROOT="$bootstrap" GOTOOLCHAIN=local "$bootstrap/bin/go" env GOVERSION)
	[[ "$version" =~ ^go[0-9]+\.[0-9]+\.[0-9]+$ ]] && printf 'go1.24.6\n%s\n' "$version" | sort -V -C ||
		{ echo "Go bootstrap 1.24.6 or later required" >&2; exit 2; }
	flags+=(CONFIG_GOLANG_BUILD_BOOTSTRAP= "CONFIG_GOLANG_EXTERNAL_BOOTSTRAP_ROOT=$bootstrap")
fi
printf 'Building %s %s in %s with %s jobs\n' "$target" "$rev" "$work" "$jobs"
"$project/scripts/sources.sh" "$work"
cd "$work/src"
"$project/scripts/apply-patches.sh" "$PWD" ../ext
if [[ -n "${XWRT_RELEASE_TAG:-}" ]]; then
	printf '%s\n' "$XWRT_RELEASE_TAG" > package/luci-app-xwrt-ota/root/usr/share/xwrt-ota/tag
fi
"$project/scripts/prepare-files.sh" "$target" "$PWD"
cp "$project/configs/$target.config" .config
printf '%s\n' "$rev" > files/etc/xwrt_version
make defconfig
"$project/scripts/check-config.sh" "$project/configs/$target.config" .config
make "${flags[@]}" -j"$jobs" download
make "${flags[@]}" buildinfo
if ! make "${flags[@]}" -j"$jobs"; then
	# Retry only failed packages, keeping the toolchain and all successful builds.
	[[ ${BUILD_LOG:-} == 1 && -s logs/package/error.txt ]] || exit 1
	mapfile -t failed < <(awk '$1=="ERROR:" && $2 ~ /^package\/[a-zA-Z0-9_+./-]+$/ && $3=="failed" {print $2}' logs/package/error.txt | sort -u)
	(( ${#failed[@]} )) || exit 1
	for pkg in "${failed[@]}"; do
		printf 'Retrying %s serially without ccache\n' "$pkg"
		CCACHE_DISABLE=1 make "${flags[@]}" -j1 V=s "$pkg/clean" "$pkg/compile" >> "$work/retry.log" 2>&1 || {
			tail -n 100 "$work/retry.log" >&2
			exit 1
		}
	done
	make "${flags[@]}" -j"$jobs"
fi
"$project/scripts/verify.sh" "$target" "$work" "$rev"
