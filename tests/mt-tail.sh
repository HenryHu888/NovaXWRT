#!/bin/bash
set -euo pipefail
umask 077
img=$1
r=$2
helper=$3
mode=$4
receiver=$5
scope=$6
case "$mode" in direct|box|socks) ;; *) exit 2 ;; esac
case "$receiver" in micro|nagle|nodelay|upstream|downstream) ;; *) exit 2 ;; esac
case "$scope" in
	full|china|diag|brief|split|baseline|allowlist|fan|hardware|services|deferred|web|pending) ;;
	burst-h1|burst-h2|burst-fail|burst-stall|burst-stall-long) export BURST_MODE="${scope#burst-}" ;;
	*) exit 2 ;;
esac
if [[ "$mode" == direct && ( "$scope" == china || "$scope" == diag ) ]]; then exit 2; fi
if [[ "$scope" == split || "$scope" == baseline ]]; then
	[[ "$mode" == box && "$receiver" == nodelay ]] || exit 2
	export NOVAX_SPLIT="$scope"
fi
d=$(mktemp -d "$PWD/lab-mt.XXXXXXXX")
trap 'rm -rf -- "$d"' EXIT
echo "$r $mode $receiver $scope $(getconf CLK_TCK)"
python3 - "$img" "$d" <<'PY'
import sys,tarfile,pathlib
with tarfile.open(sys.argv[1]) as tar:
 ent,=[e for e in tar if e.name.endswith('/root') and e.isfile()]
 pathlib.Path(sys.argv[2],"fs").write_bytes(tar.extractfile(ent).read())
PY
# The enclosing directory stays private. Preserve the image's read bits for uhttpd.
(umask 000; unsquashfs -excludes -processors 1 -no-progress -no-xattrs -d "$d/root" "$d/fs" dev >/dev/null)
version="$d/root/etc/xwrt_version"
if [[ ! -f "$version" ]]; then version="$d/root/etc/novaxwrt_version"; fi
test "$(cat "$version")" = "$r"
case "$scope" in
	allowlist|fan|hardware|services|deferred|web) guest="mt-$scope.sh" ;;
	*)
		guest=mt-tail-inside.sh
		cp "$helper" "$d/root/tmp/mock-isp"
		printf '%s\n' "$mode" >"$d/root/tmp/mode"
		printf '%s\n' "$receiver" >"$d/root/tmp/receiver"
		printf '%s\n' "$scope" >"$d/root/tmp/scope"
		cp "$(dirname "$0")"/mt-split.sh "$d/root/tmp/mt-split.sh"
		openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj '/CN=fixture.example.org' -keyout "$d/root/tmp/key.pem" -out "$d/root/tmp/test.crt" -addext 'subjectAltName=DNS:cp.cloudflare.com,DNS:*.audit.example.org,DNS:*.aliyun.com,DNS:dns.alidns.com,IP:223.5.5.5,IP:1.12.12.12,IP:1.1.1.1,IP:8.8.8.8' >/dev/null 2>&1
		;;
esac
cp "$(dirname "$0")/$guest" "$d/root/tmp/test.sh"
echo 'PASS MT firmware SquashFS and embedded revision'
unshare -Urnmpf --mount-proc --propagation private bash -ec '
cd "$1/root"
test "$(ls /proc/self/ns/net)" = /proc/self/ns/net
ip link set lo up
for addr in 198.51.100.1 10.77.0.1 223.5.5.5 1.12.12.12 1.1.1.1 8.8.8.8 11.0.0.1 11.0.0.2 11.0.9.9; do ip addr add "$addr/32" dev lo; done
test -z "$(ip route show default)"
test "$(ip -o link |wc -l)" = 1
mkdir -p dev proc
mount -t proc proc proc
for f in null urandom random zero; do touch dev/$f; mount --bind /dev/$f dev/$f; done
exec chroot . /bin/sh /tmp/test.sh
' _ "$d"
