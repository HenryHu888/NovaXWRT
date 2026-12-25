#!/usr/bin/env bash
set -euo pipefail

# Assemble a clean merged files/ overlay for the requested target platform
# so target-specific files never leak across platforms.
#
# Usage:
#   ./scripts/prepare-files.sh <mt3600be|x86_64> <immortalwrt_src_dir>

TARGET="${1:?Usage: $0 <mt3600be|x86_64> <immortalwrt_src_dir>}"
SRC_DIR="${2:?Usage: $0 <mt3600be|x86_64> <immortalwrt_src_dir>}"
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

case "$TARGET" in
	mt3600be|x86_64) ;;
	*)
		echo "ERROR: Unsupported target '$TARGET' (expected mt3600be or x86_64)" >&2
		exit 1
		;;
esac

rm -rf "$SRC_DIR/files"
mkdir -p "$SRC_DIR/files"

cp -a "$REPO_ROOT/files-common/." "$SRC_DIR/files/"
cp -a "$REPO_ROOT/files-${TARGET}/." "$SRC_DIR/files/"

# Ensure executable permissions on scripts in files/
find "$SRC_DIR/files/etc/uci-defaults" -type f -exec chmod +x {} + 2>/dev/null || true
find "$SRC_DIR/files/etc/init.d" -type f -exec chmod +x {} + 2>/dev/null || true
find "$SRC_DIR/files/etc/rc.button" -type f -exec chmod +x {} + 2>/dev/null || true
find "$SRC_DIR/files/etc/hotplug.d" -type f -exec chmod +x {} + 2>/dev/null || true
find "$SRC_DIR/files/usr/share/v6dns-policy" -type f -name '*.sh' -exec chmod +x {} + 2>/dev/null || true

echo "==> Prepared clean files/ overlay for target '${TARGET}' at $SRC_DIR/files"
