#!/usr/bin/env bash
# Each invocation builds a committed snapshot in a fresh container mount.
set -euo pipefail
cd "$(dirname "$0")/.."
case "${1:-all}" in
	mt3600be|x86_64) targets=("$1") ;;
	all) targets=(mt3600be x86_64) ;;
	*) printf 'Usage: %s [all|mt3600be|x86_64]\n' "$0" >&2; exit 2 ;;
esac
# Keep the SSH destination in the caller's environment, outside the source archive.
if [[ ! "${XWRT_BUILD_HOST:-}" =~ ^[a-zA-Z0-9][a-zA-Z0-9._-]*$ ]]; then
	printf '%s\n' 'Set XWRT_BUILD_HOST to the SSH alias of your Linux build host.' >&2
	exit 2
fi
remote=(ssh -o BatchMode=yes -o StrictHostKeyChecking=yes -o UpdateHostKeys=no -o ClearAllForwardings=yes "$XWRT_BUILD_HOST")
rev=$(git rev-parse HEAD)
release=${XWRT_RELEASE_TAG:-$(git tag --points-at "$rev" --list 'v????.??.??-r*')}
[[ -z "$release" || "$release" =~ ^v[0-9]{4}\.[0-9]{2}\.[0-9]{2}-r[1-9][0-9]{0,5}$ ]] ||
	{ echo "Expected a single XWRT tag vYYYY.MM.DD-rN" >&2; exit 2; }
archive=$(mktemp)
trap 'rm -f -- "$archive"' EXIT
git archive --format=tar "$rev" >"$archive"
if command -v sha256sum >/dev/null; then sum=(sha256sum); else sum=(shasum -a 256); fi
digest=$("${sum[@]}" "$archive" | cut -d' ' -f1)
[[ "$digest" =~ ^[0-9a-f]{64}$ ]]
for target in "${targets[@]}"; do
	tag=$("${remote[@]}" 'umask 077; cd "$HOME" && mkdir -p .cache/xwrt && mktemp -d xwrt-build.XXXXXXXX')
	[[ "$tag" =~ ^xwrt-build\.[[:alnum:]]{8}$ ]]
	echo "$tag $rev $target"
	"${remote[@]}" "cd '$tag' && cat > source.tar" <"$archive"
	"${remote[@]}" "cd '$tag' && podman run --pull=never --rm --userns=keep-id \
		-v \"\$PWD:/work:Z\" -v \"\$HOME/.cache/xwrt:/cache:z\" -w /work -i \
		-e XWRT_CACHE_DIR=/cache -e XWRT_RELEASE_TAG='$release' -e TARGET='$target' -e REV='$rev' -e DIGEST='$digest' \
		localhost/openwrt-builder:ubuntu2404 bash -se" <<'BUILD'
set -euo pipefail
printf '%s  source.tar\n' "$DIGEST" | sha256sum -c -
test "$(git get-tar-commit-id < source.tar)" = "$REV"
mkdir custom
tar xf source.tar -C custom
exec /work/custom/scripts/build.sh "$TARGET" /work "$REV"
BUILD
done
