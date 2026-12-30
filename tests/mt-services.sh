#!/bin/sh
# Disposable firmware extraction, PID namespace, no host network or sysfs.
set -e
[ "$$" = 1 ] && [ ! -e /sys/class/net ] && [ -f /etc/xwrt_version ] || exit 2
export PATH=/bin:/sbin:/usr/bin:/usr/sbin
mkdir -p /tmp/.uci /tmp/run /tmp/lock /tmp/log /etc/crontabs /sys/class/block
printf "config wifi-device 'radio0'\n option type 'mtwifi'\nconfig wifi-iface 'main'\n option mode 'ap'\n" >/etc/config/wireless
(
	. /lib/functions.sh
	. /etc/init.d/wpad
	procd_open_instance() { echo "$1"; }
	procd_set_param() { :; }
	procd_add_jail() { :; }
	procd_close_instance() { :; }
	chown() { :; }
	check_wpad() {
		found=$(start_service "$2" | xargs)
		test "$found" = "$1" || { echo "unexpected wpad instances $found"; exit 1; }
	}
	check_wpad hostapd
	uci set wireless.main.disabled=1
	check_wpad ''
	check_wpad hostapd hostapd
	uci set wireless.main.disabled=0
	uci set wireless.main.device=radio0
	uci set wireless.radio0.disabled=1
	check_wpad ''
	uci set wireless.radio0.disabled=0
	check_wpad 'hostapd supplicant' supplicant
	printf "config wifi-iface 'client'\n option mode 'sta'\n option disabled '1'\n" >>/etc/config/wireless
	check_wpad hostapd
	uci set wireless.client.disabled=0
	check_wpad 'hostapd supplicant'
	uci set wireless.main.disabled=1
	check_wpad supplicant
	uci set wireless.main.disabled=0
	uci set wireless.client.disabled=1
	check_wpad hostapd
	uci set wireless.radio0.type=mac80211
	check_wpad 'hostapd supplicant'
)
grep -q 'WPAD_NOT_READY' /usr/share/ucode/mtwifi/wpad.uc
echo 'PASS Wi-Fi off, AP, STA, mixed, disabled radio and direct service startup'
(
	. /lib/functions.sh
	. /etc/init.d/blockd
	mkdir /sys/class/block/mtdblock0 /sys/class/block/zram0
	echo 'config global' >/etc/config/fstab
	! xwrt_need_blockd || exit 1
	xwrt_need_blockd hotplug
	mkdir /sys/class/block/sda
	xwrt_need_blockd
	rmdir /sys/class/block/sda
	echo 'config mount' >>/etc/config/fstab
	xwrt_need_blockd
	echo 'config swap' >/etc/config/fstab
	xwrt_need_blockd
)
printf '#!/bin/sh\necho "$*" >>/tmp/blocks\n' >/etc/init.d/blockd
pidof() { return 1; }
ubus() { :; }
ACTION=add
for DEVNAME in mtdblock0 ubiblock0 zram0; do . /etc/hotplug.d/block/09-xwrt-blockd; done
test ! -f /tmp/blocks
DEVNAME=sda
. /etc/hotplug.d/block/09-xwrt-blockd
ACTION=remove
. /etc/hotplug.d/block/09-xwrt-blockd
test "$(cat /tmp/blocks)" = "$(printf 'enabled\nstart hotplug\n')"
unset -f pidof ubus
echo 'PASS idle storage, fstab, cold disk and hotplug'
printf '#!/bin/sh\nexit 0\n' >/etc/init.d/cron
printf '#!/bin/sh\necho sync >>/tmp/dns-sync\n' >/usr/sbin/v6dns-policy-apply
printf 'config global\nconfig global_delay\n option start_daemon 1\n' >/etc/config/passwall
printf 'config dnsmasq\n' >/etc/config/dhcp
echo '1 2 * * * echo admin' >/etc/crontabs/root
mkdir -p /tmp/etc/passwall/script_func /tmp/etc/passwall/bin
echo 'ENABLED_DEFAULT_ACL=1' >/tmp/etc/passwall/var
setup_cron() {
	sh -c 'set -- source; . /usr/share/passwall/app.sh; ENABLED=0; ENABLED_DEFAULT_ACL=1; start_crontab'
}
setup_cron
setup_cron
grep -Fxq '1 2 * * * echo admin' /etc/crontabs/root
test "$(grep -Fc '/usr/share/passwall/monitor.sh once ' /etc/crontabs/root)" = 1
test "$(wc -l </etc/crontabs/root)" = 2
monitor=/usr/share/passwall/monitor.sh
worker=/tmp/etc/passwall/script_func/worker
printf '9999999\n123\nsleep 180 >/dev/null 2>&1\n' >"$worker"
# A service transition must win against a concurrent scheduled check.
(
	exec 7>/var/lock/passwall.lock
	flock -n 7
	"$monitor" once
	test "$(head -1 "$worker")" = 9999999
)
"$monitor" once
pid=$(head -1 "$worker")
kill -0 "$pid"
test "$(cat /tmp/dns-sync)" = sync
"$monitor" once
test "$(head -1 "$worker")" = "$pid"
kill "$pid"
# PID reuse with a mismatched start time is also a dead worker.
sed -i '1s/.*/1/;2s/.*/0/' "$worker"
"$monitor" once
pid=$(head -1 "$worker")
test "$pid" -gt 1
kill -0 "$pid"
test "$(wc -l </tmp/dns-sync)" = 2
test "$(cat /tmp/etc/passwall/script_rstats/worker.count)" = 2
kill "$pid"
echo 10 >/tmp/etc/passwall/script_rstats/worker.count
"$monitor" once
test "$(head -1 "$worker")" = "$pid"
sh -c 'set -- source; . /usr/share/passwall/app.sh; stop_crontab'
test "$(cat /etc/crontabs/root)" = '1 2 * * * echo admin'
rm /tmp/etc/passwall/var
"$monitor" once
echo 'PASS PassWall cron, service lock, process recovery, PID reuse, restart limit and cleanup'
