#!/usr/bin/env bash
set -euo pipefail
unset PYTHONOPTIMIZE
export PYTHONDONTWRITEBYTECODE=1
here=$(cd "$(dirname "$0")" && pwd)
usage() {
	cat <<'EOF'
tests/run.sh source
tests/run.sh native PATCHED_SRC
tests/run.sh mosdns MOSDNS_DIR
tests/run.sh anytls SING_BOX_DIR
tests/run.sh sdk MT_SRC X86_SRC
tests/run.sh feeds MT_SRC X86_SRC
tests/run.sh mt MT_OUTPUT
tests/run.sh x86 X86_OUTPUT OVMF [kvm|tcg]
tests/run.sh pppoe X86_OUTPUT OVMF X86_PPPOE_SERVER [kvm|tcg]
tests/run.sh ui NEW_DIRECTORY [MT_WWW]
EOF
}
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
case "${1:-help}" in
	source)
		python3 "$here/check-source.py"
		python3 "$here/check-wan.py"
		;;
	native)
		src=$(realpath "${2:?patched ImmortalWrt tree}")
		pw="$src/feeds/luci/applications/luci-app-passwall/root"
		lib=()
		if [[ -n "${UCODE_LIB:-}" ]]; then lib+=(-L "$UCODE_LIB/*.so"); fi
		for dir in "$src"/package/luci-app-*/root/usr/share/ucode/novax; do
			lib+=(-L "${dir%/*}/*.uc")
		done
		for file in "$src"/package/luci-app-*/root/usr/share/{rpcd/ucode/luci.*,novax-devices/apply.uc,onboarding/import.uc,v6dns-policy/gen-config.uc,xwrt-ota/worker.uc} \
				"$src"/package/luci-app-novax-fanctrl/root/usr/sbin/fanctrl-daemon; do
			ucode "${lib[@]}" -c -o /dev/null "$file"
		done
		python3 "$here/check-uci.py"
		unshare -Urmn sh -ec 'mount -t tmpfs -o mode=755 tmpfs /run; exec python3 "$1"' sh "$here/check-onboarding.py"
		python3 "$here/check-novax-devices.py"
		python3 "$here/novax-package-defaults.py" "$pw"
		python3 "$here/novax-passwall.py" "$pw/usr/share/passwall"
		;;
	mosdns)
		src=$(realpath "${2:?patched MosDNS tree}")
		cp -a "$src"/{go.mod,go.sum,coremain,mlog,pkg,plugin} "$work/"
		cd "$work"
		for test in "$here"/mosdns/*_test.go; do
			case "$(sed -n 's/^package //p' "$test")" in
				cache)
					dest=plugin/executable/cache
					if [[ $test == */expiry_test.go ]]; then dest=pkg/cache; fi ;;
				domain_set) dest=plugin/data_provider/domain_set ;;
				xwrt) dest=plugin/executable/xwrt ;;
				pool) dest=pkg/pool ;;
				sequence) dest=plugin/executable/sequence ;;
				concurrent_map) dest=pkg/concurrent_map ;;
				fastforward) dest=plugin/executable/forward ;;
				upstream) dest=pkg/upstream ;;
				transport) dest=pkg/upstream/transport ;;
				doh) dest=pkg/upstream/doh ;;
				*) exit 1 ;;
			esac
			cp "$test" "$dest/xwrt_${test##*/}"
		done
		export GOWORK=off CGO_ENABLED=1
		go test -mod=readonly -race -count=8 -run '^Test(Nova|XWRT)' \
			./pkg/cache ./pkg/pool ./plugin/executable/sequence ./plugin/data_provider/domain_set ./pkg/concurrent_map ./pkg/upstream ./pkg/upstream/transport ./pkg/upstream/doh ./plugin/executable/cache ./plugin/executable/forward ./plugin/executable/xwrt
		go test -mod=readonly -run '^$' -bench XWRT -benchmem ./pkg/cache ./pkg/pool ./plugin/executable/cache ./plugin/data_provider/domain_set
		;;
	anytls)
		src=$(realpath "${2:?patched sing-box tree}")
		module=sing-anytls-0.0.11
		cp -a "$src"/{go.mod,go.sum} "$src/$module" "$src/sing-udp" "$work/"
		cd "$work"
		for pkg in pipe session; do
			cp "$here/perf/${pkg}_test.go" "$module/$pkg/xwrt_test.go"
		done
		cp "$here"/perf/{tcp_readv,udp,udp_heap}_test.go sing-udp/common/bufio/
		GOWORK=off CGO_ENABLED=1 go test -mod=readonly -race -count=15 \
			github.com/anytls/sing-anytls/{pipe,session}
		GOWORK=off CGO_ENABLED=1 go test -mod=readonly -race -count=8 \
			-run '^Test(XWRT|PacketBatchUDP|ConnectedPacketBatchUDP|CopyPacket|NATPacketBatchWriter)' \
			github.com/sagernet/sing/common/bufio
		;;
	feeds)
		# Opt-in network check, using the release keys installed into each root.
		for tree in "${2:?MT source tree}" "${3:?x86 source tree}"; do
			tree=$(realpath "$tree")
			roots=("$tree"/build_dir/target-*/root-*)
			[[ ${#roots[@]} == 1 && -d "${roots[0]}" ]]
			etc=${roots[0]}/etc/apk
			indices=0
			while read -r url; do
				[[ "$url" == https://*/packages.adb ]]
				curl -fsSL --proto '=https' --proto-redir '=https' --connect-timeout 10 --max-time 60 \
					--retry 2 -o "$work/packages.adb" "$url"
				"$tree/staging_dir/host/bin/apk" --no-network --keys-dir "$etc/keys" verify "$work/packages.adb"
				echo "PASS $url"
				((++indices))
			done < "$etc/repositories.d/distfeeds.list"
			[[ "$indices" == 6 ]]
		done
		;;
	sdk)
		mt=$(realpath "${2:?MT source tree}")
		x86=$(realpath "${3:?x86 source tree}")
		for tree in "$mt" "$x86"; do
			sh "$here/check-ppp.sh" "$tree"/build_dir/target-*/root-*/lib/netifd/proto/ppp.sh
			sh "$here/check-dnsmasq.sh" "$tree"/build_dir/target-*/root-*/etc/init.d/dnsmasq
		done
		roots=("$mt"/build_dir/target-*/root-mediatek)
		dirs=("$mt"/build_dir/target-*/datconf/datconf)
		[[ ${#roots[@]} == 1 && ${#dirs[@]} == 1 ]]
		share="${roots[0]}/usr/share"
		d=${dirs[0]}
		k=$d/../kvcutil
		mkdir "$work/mtwifi"
		cp "$share/ucode/mtwifi/converter.uc" "$work/mtwifi/"
		sed "s@/usr/share/schema/mtwifi@$share/schema/mtwifi@g" "$share/ucode/mtwifi/defaults.uc" >"$work/mtwifi/defaults.uc"
		gcc '-DL1PROFILE_PATH="/etc/wireless/l1profile.dat"' -DMAX_VALUE_INDEX=64 -shared -fPIC \
			-I"${NATIVE:?native ucode prefix}/include" -I"$d" -I"$k" "$d/ucode/datconf.c" \
			"$d/libdatconf.c" "$k/libkvcutil.c" -L"$NATIVE/lib" -lucode -o "$work/datconf.so"
		ucode -L "${UCODE_LIB:-$NATIVE/lib/ucode}/*.so" -L "$work/*.so" -L "$work/*.uc" "$here/check-mtwifi.uc"
		MTWIFI_SHARE="$share" python3 "$here/check-novax-devices.py"
		;;
	mt|x86|pppoe)
		out=$(realpath "${2:?verified output directory}")
		(cd "$out" && sha256sum -c SHA256SUMS)
		rev=$(cat "$out/revision")
		[[ "$rev" =~ ^[0-9a-f]{40}$ ]]
		export CGO_ENABLED=0 GO111MODULE=off GOPROXY=off
		if [[ "$1" == mt ]]; then
			[[ "$(uname -m)" == aarch64 ]]
			img=("$out"/*-sysupgrade.bin)
			[[ ${#img[@]} == 1 && -f "${img[0]}" ]]
			GOARCH=arm64 go build -trimpath -o "$work/tail" "$here"/{isolated-isp,dns-tail,dns-burst}.go
			for scope in hardware services deferred fan allowlist web; do
				"$here/mt-tail.sh" "${img[0]}" "$rev" "$work/tail" box nodelay "$scope"
			done
			"$here/mt-tail.sh" "${img[0]}" "$rev" "$work/tail" direct nodelay pending >"$work/pending.log" 2>&1 || {
				grep -E '^q .* (invalid|refused|timeout|servfail)$|bad replies' "$work/pending.log" | tail -n 5 || tail -n 10 "$work/pending.log"
				exit 1
			}
			test "$(grep -c '^q pending .* ok$' "$work/pending.log")" = 384
			test "$(grep -c '^q after .* ok$' "$work/pending.log")" = 64
			echo 'PASS 384 delayed DNS lookups and 64 recovery queries'
			"$here/mt-tail.sh" "${img[0]}" "$rev" "$work/tail" box nodelay split >"$work/split.log" || {
				tail -n 25 "$work/split.log"; exit 1
			}
			python3 "$here/summarize-split.py" "$work/split.log"
			for scope in burst-h1 burst-h2 burst-fail burst-stall-long; do
				"$here/mt-tail.sh" "${img[0]}" "$rev" "$work/tail" box nodelay "$scope" >"$work/$scope.log" 2>&1 || {
					tail -n 25 "$work/$scope.log"; exit 1
				}
				echo "PASS $scope"
			done
			python3 "$here/passwall-maintenance.py" "${img[0]}" "$rev"
		else
			img=("$out"/*-efi.qcow2)
			[[ ${#img[@]} == 1 && -f "${img[0]}" ]]
			GOARCH=amd64 go build -trimpath -o "$work/isp" "$here/isolated-isp.go"
			opts=("${img[0]}" "$work/isp" "$rev" --ovmf "${3:?OVMF directory}")
			if [[ $1 == pppoe ]]; then
				python3 "$here/isolated-x86.py" "${opts[@]}" --profile wan-pppoe --scenario fresh \
					--pppoe-server "${4:?OpenWrt x86_64 pppoe-server}" --accel "${5:-tcg}"
				exit 0
			fi
			opts+=(--accel "${4:-tcg}")
			for scenario in full fresh hot; do
				python3 "$here/isolated-x86.py" "${opts[@]}" --scenario "$scenario"
			done
			python3 "$here/isolated-x86.py" "${opts[@]}" --profile devices
			for profile in wan-resume wan-proxy; do
				python3 "$here/isolated-x86.py" "${opts[@]}" --profile "$profile" --scenario fresh
			done
		fi
		;;
	ui)
		dest=${2:?new UI directory}
		if [[ -n ${3:-} ]]; then
			XWRT_MT_WWW=$(realpath "$3")
			cmp "$here/../luci/brand/logo.svg" "$XWRT_MT_WWW/luci-static/vantage/logo.svg"
			export XWRT_MT_WWW
		fi
		mkdir -p "$dest/source"
		"$here/vantage/prepare.sh" "$dest/source"
		for part in all onboarding; do
			python3 "$here/vantage/check.py" "$dest/source" "$dest/$part" --part "$part"
		done
		;;
	help|-h|--help) usage ;;
	*) usage >&2; exit 2 ;;
esac
