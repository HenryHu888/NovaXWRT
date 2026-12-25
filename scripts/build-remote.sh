#!/usr/bin/env bash
set -euo pipefail

# Remote container-isolated build driver for dual-platform ImmortalWrt 25.12.
# Configure your build server via environment variables or an untracked .env.local file.
#
# Example:
#   BUILD_HOST=my-builder REMOTE_DIR='$HOME/immortalwrt-dual-build' ./scripts/build-remote.sh mt3600be

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if [ -f "$REPO_ROOT/.env.local" ]; then
	# shellcheck source=/dev/null
	. "$REPO_ROOT/.env.local"
fi

TARGET="${1:-all}"
BUILD_HOST="${BUILD_HOST:-your-build-server}"
REMOTE_DIR="${REMOTE_DIR:-\$HOME/immortalwrt-dual-build}"
CONTAINER_IMG="${CONTAINER_IMG:-localhost/openwrt-builder:ubuntu2404}"
BUILD_JOBS="${BUILD_JOBS:-$(nproc 2>/dev/null || echo 16)}"

if [ "$BUILD_HOST" = "your-build-server" ]; then
	echo "ERROR: Please set BUILD_HOST (e.g. BUILD_HOST=my-linux-host ./scripts/build-remote.sh mt3600be)" >&2
	exit 1
fi

run_target() {
	local tgt="$1"
	echo "==> Syncing customization project to ${BUILD_HOST}:${REMOTE_DIR}/custom ..."
	rsync -avz --delete \
		--exclude='.git' \
		--exclude='output' \
		--exclude='.env' \
		--exclude='.env.local' \
		"$REPO_ROOT/" "${BUILD_HOST}:${REMOTE_DIR}/custom/"

	echo "==> Building target '${tgt}' inside Ubuntu 24.04 container on ${BUILD_HOST} ..."
	ssh "$BUILD_HOST" "REMOTE_DIR=${REMOTE_DIR} TARGET=${tgt} CONTAINER_IMG=${CONTAINER_IMG} BUILD_JOBS=${BUILD_JOBS} bash -s" <<'REMOTE_EOF'
set -euo pipefail
eval "WORK_DIR=${REMOTE_DIR}"
mkdir -p "$WORK_DIR/ccache"

podman run --rm --userns=keep-id --security-opt label=disable \
	-v "$WORK_DIR:/work:Z" \
	-e CCACHE_DIR=/work/ccache \
	-e FORCE_UNSAFE_CONFIGURE=0 \
	"$CONTAINER_IMG" \
	bash -euo pipefail -c "
		cd /work/src
		/work/custom/scripts/apply-patches.sh /work/src /work/ext
		/work/custom/scripts/prepare-files.sh ${TARGET} /work/src
		cp -f /work/custom/configs/${TARGET}.config /work/src/.config
		make defconfig
		make download -j16
		make -j${BUILD_JOBS}
	"
REMOTE_EOF
}

case "$TARGET" in
	mt3600be|x86_64)
		run_target "$TARGET"
		;;
	all)
		run_target mt3600be
		run_target x86_64
		;;
	*)
		echo "Usage: $0 [mt3600be|x86_64|all]" >&2
		exit 1
		;;
esac
