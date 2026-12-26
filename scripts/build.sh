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
jobs=${JOBS:-$(nproc)}
[[ "$jobs" =~ ^[1-9][0-9]{0,2}$ ]] || exit 2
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
"$project/scripts/prepare-files.sh" "$target" "$PWD"
cp "$project/configs/$target.config" .config
printf '%s\n' "$rev" > files/etc/xwrt_version
make defconfig
grep -Fxq 'CONFIG_VERSION_DIST="XWRT"' .config
grep -Fxq "$(grep '^CONFIG_TARGET_OPTIMIZATION=' "$project/configs/$target.config")" .config
if grep -Eq '^CONFIG_PACKAGE_.*fullcone.*=y' .config; then exit 1; fi
make "${flags[@]}" -j"$jobs" download
make "${flags[@]}" buildinfo
make "${flags[@]}" -j"$jobs"
"$project/scripts/verify.sh" "$target" "$work" "$rev"
