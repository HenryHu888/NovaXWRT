#!/bin/sh
# Only run as PID 1 in the disposable ARM sysupgrade chroot, with no sysfs.
set -e
[ "$$" = 1 ] && [ ! -e /sys/class/net ] && [ -f /etc/xwrt_version ] || exit 2
export PATH=/bin:/sbin:/usr/bin:/usr/sbin
awk -F '[[:space:]]*=[[:space:]]*' '
	$1 == "net.core.rmem_default" { buffer = $2 }
	$1 == "net.netfilter.nf_conntrack_max" { flows = $2 }
	$1 == "vm.swappiness" { swappiness = $2 }
	$1 == "vm.page-cluster" { cluster = $2 }
	END { exit !(buffer == 1048576 && flows == 131072 && swappiness == 1 && cluster == "0") }
' /etc/sysctl.d/*.conf /etc/sysctl.conf
mkdir -p /tmp/.uci /tmp/lock /tmp/run /tmp/hw/proc/irq /tmp/hw/proc/sys/net/bridge /tmp/hw/sys/devices/system/cpu/cpufreq/policy0
cd /tmp/hw
mkdir -p sys/kernel/debug/hnat sys/kernel/debug/mtketh sys/class/net etc/rc.d
: >etc/rc.d/S99mtk_smp
chmod +x etc/rc.d/S99mtk_smp
printf "config globals 'globals'\n" >/etc/config/network
printf "config system 'system'\n" >/etc/config/system
printf 'schedutil performance\n' > sys/devices/system/cpu/cpufreq/policy0/scaling_available_governors
printf '0-3\n' >sys/devices/system/cpu/online
for name in smp.sh mtkhnat; do
	sed 's@/sys/@/tmp/hw/sys/@g;s@/proc/@/tmp/hw/proc/@g;s@proc/tmp/hw/sys/@proc/sys/@g' /sbin/$name >"$name"
done
for name in /etc/uci-defaults/96-mt3600be-hw-tuning /lib/novax-hnat.sh /etc/init.d/turboacc \
	/etc/hotplug.d/net/30-ext-devices-rps-setting /usr/sbin/novax-forwarding /usr/share/hnat-detect/firewall.sh; do
	sed 's@/sys/@/tmp/hw/sys/@g;s@/proc/@/tmp/hw/proc/@g;s@/etc/rc.d/@/tmp/hw/etc/rc.d/@g;s@/lib/novax-hnat.sh@/tmp/hw/novax-hnat.sh@g' "$name" >"${name##*/}"
done
sed -i 's@/lib/novax-hnat.sh@/tmp/hw/novax-hnat.sh@g' mtkhnat
# Replace only the endpoint scanner. Its own tests depend on real netifd.
sed -i 's@/usr/bin/ucode /usr/share/ucode/hnat/detect.uc@true@' firewall.sh
sh 96-mt3600be-hw-tuning
# Test the package's real module detection using the image's kernel directory.
version=$(basename /lib/modules/*)
sed "s/kernel_ver=.*/kernel_ver=$version/" /etc/uci-defaults/turboacc >auto
sh auto
uci commit
test "$(uci get network.globals.packet_steering)" = 0
test "$(uci get turboacc.config.fastpath)" = mediatek_hnat
test "$(uci get turboacc.config.fastpath_mh_bind_rate)" = 30
test "$(uci get turboacc.config.tcpcca)" = bbr
test "$(uci get cpufreq.cpufreq.governor0)" = schedutil
! uci -q get cpufreq.cpufreq.maxfreq0 || exit 1
test "$(uci get 'firewall.@defaults[0].flow_offloading')" = 0
test "$(uci get 'firewall.@defaults[0].flow_offloading_hw')" = 0
echo 'PASS S10 defaults, module detection, schedutil without OPP clamps, one offload'
echo enabled >sys/kernel/debug/hnat/hook_toggle
run_turbo() {
	(
		set +e
		. /lib/functions.sh
		. ./turboacc
		lsmod() { true; }
		sysctl() { true; }
		start_service
	)
}
hook() { cat sys/kernel/debug/hnat/hook_toggle; }
sh mtkhnat
test "$(hook)" = enabled
test "$(cat proc/sys/net/bridge/bridge-nf-call-iptables)" = 0
run_turbo
test "$(hook)" = enabled
test "$(cat sys/kernel/debug/hnat/hnat_setting)" = '7 0'
uci set mtkhnat.global.enable=0
sh mtkhnat
test "$(hook)" = 0
echo disabled >sys/kernel/debug/hnat/hook_toggle
run_turbo
test "$(hook)" = disabled
uci set mtkhnat.global.enable=1
uci set mtkhnat.global.hqos=1
uci set 'firewall.@defaults[0].flow_offloading=1'
echo enabled >sys/kernel/debug/hnat/hook_toggle
sh firewall.sh
test "$(hook)" = 0
echo disabled >sys/kernel/debug/hnat/hook_toggle
run_turbo
test "$(hook)" = disabled
uci set 'firewall.@defaults[0].flow_offloading=0'
sh mtkhnat
test "$(cat proc/sys/net/bridge/bridge-nf-call-iptables)" = 1
test "$(cat proc/sys/net/bridge/bridge-nf-call-ip6tables)" = 1
run_turbo
test "$(hook)" = 1
uci set 'firewall.@defaults[0].flow_offloading=1'
uci set 'firewall.@defaults[0].flow_offloading_hw=1'
uci set network.globals.packet_steering=2
uci set turboacc.config.fastpath=disabled
uci set turboacc.config.tcpcca=cubic
uci set cpufreq.cpufreq.governor0=ondemand
uci set cpufreq.cpufreq.maxfreq0=1300000
uci set eqos.config.enabled=1
uci commit
sh 96-mt3600be-hw-tuning
sh auto
test "$(uci get network.globals.packet_steering)" = 2
test "$(uci get turboacc.config.fastpath)" = disabled
test "$(uci get turboacc.config.tcpcca)" = cubic
test "$(uci get cpufreq.cpufreq.governor0)" = ondemand
test "$(uci get cpufreq.cpufreq.maxfreq0)" = 1300000
test "$(uci get 'firewall.@defaults[0].flow_offloading_hw')" = 1
test "$(uci get eqos.config.enabled)" = 1
test "$(uci get mtkhnat.global.hqos)" = 1
mv sys/kernel/debug/hnat sys/kernel/debug/none
run_turbo
mv sys/kernel/debug/none sys/kernel/debug/hnat
echo 'PASS S19/S90, fw4 conflict, manual settings, HQoS, disabled and missing hook'
net=sys/class/net
for nic in lan wan ra0 usb0; do
	mkdir -p "$net/$nic/device" "$net/$nic/queues/rx-0" "$net/$nic/of_node"
	echo 0 >"$net/$nic/queues/rx-0/rps_cpus"
done
for nic in lan wan; do echo mediatek,eth-mac >"$net/$nic/of_node/compatible";done
echo 4 >"$net/wan/queues/rx-0/rps_cpus"
printf '           CPU0 CPU1 CPU2 CPU3\n' >proc/interrupts
echo f >proc/irq/default_smp_affinity
for pair in 74:221 75:222 76:223 77:224 78:229 79:224 80:237 81:238; do
	n=${pair%:*}
	mkdir -p proc/irq/$n
	echo f >proc/irq/$n/smp_affinity
	echo "$n: 0 0 0 0 GICv3 ${pair#*:} Level eth" >>proc/interrupts
done
mkdir -p proc/irq/99
echo f >proc/irq/99/smp_affinity
echo '99: 0 0 0 0 PCI-MSI 221 Level other' >>proc/interrupts
echo 8 >proc/irq/76/smp_affinity
# Exercise the packaged SDK branch and IRQ map with synthetic device nodes.
mkdir -p proc/device-tree
echo mediatek,mt7987 >proc/device-tree/compatible
touch proc/modules
sed -i '/^\. \/lib\/functions.sh/a l1dat() { :; }; logger() { :; }' smp.sh
sh smp.sh
test "$(cat proc/irq/74/smp_affinity)" = 1
test "$(cat proc/irq/75/smp_affinity)" = 2
test "$(cat proc/irq/76/smp_affinity)" = 8
test "$(cat proc/irq/77/smp_affinity)" = f
test "$(cat proc/irq/79/smp_affinity)" = f
test "$(cat proc/irq/99/smp_affinity)" = f
test "$(cat "$net/lan/queues/rx-0/rps_cpus")" = e
test "$(cat "$net/wan/queues/rx-0/rps_cpus")" = 4
echo f >proc/irq/74/smp_affinity
echo 0-2 >sys/devices/system/cpu/online
sh smp.sh
test "$(cat proc/irq/74/smp_affinity)" = f
echo 0-3 >sys/devices/system/cpu/online
for action in remove add; do
	ACTION=$action INTERFACE=usb0 sh 30-ext-devices-rps-setting
done
test "$(cat "$net/usb0/queues/rx-0/rps_cpus")" = 8
echo 2 >"$net/usb0/queues/rx-0/rps_cpus"
ACTION=add INTERFACE=usb0 sh 30-ext-devices-rps-setting
test "$(cat "$net/usb0/queues/rx-0/rps_cpus")" = 2
mkdir -p "$net/usb0/queues/rx-1"
echo 0 >"$net/usb0/queues/rx-0/rps_cpus"
ACTION=add INTERFACE=usb0 sh 30-ext-devices-rps-setting
test "$(cat "$net/usb0/queues/rx-0/rps_cpus")" = 0
test "$(cat proc/irq/74/smp_affinity)" = f
echo 'PASS dynamic GIC IDs, duplicates, foreign IRQ, custom affinity/RPS, CPU offline, external add/remove, multi-RX'
mkdir -p proc/net
touch proc/net/softnet_stat proc/softirqs
printf 'PPE num=2\nPPE0: entry num=8192, BIND state num=4\nPPE1: entry num=8192, BIND state num=0\n' >sys/kernel/debug/hnat/hnat_stats
printf 'gmac ppe\n0 0\n1 1\n' >sys/kernel/debug/mtketh/gdm_ppe_cfg
before=$(find proc sys -type f -exec sha256sum {} + | sort | sha256sum)
sh novax-forwarding >summary
! grep -q '^PPE' summary || exit 1
sh novax-forwarding --ppe >detail
grep -qx 'gmac=1 ppe=1' detail
test "$(grep -c 'BIND state' detail)" = 2
test "$(find proc sys -type f -exec sha256sum {} + | sort | sha256sum)" = "$before"
echo 'PASS read-only summary and opt-in per-PPE BIND aggregate, synthetic sysfs unchanged'
