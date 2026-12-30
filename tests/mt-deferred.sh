#!/bin/sh
# Disposable ARM image only. No hardware, module operations or host sysfs.
set -eu
[ "$$" = 1 ] && [ ! -e /sys/class/net ] && [ -f /etc/xwrt_version ] || exit 2
export PATH=/bin:/sbin:/usr/bin:/usr/sbin
helper=/usr/libexec/xwrt-mtwifi
dir=/var/run/xwrt-mtwifi
mkdir -p /tmp/.uci /tmp/lock /tmp/run /tmp/sysinfo /sys/module /sys/class/net
echo glinet,gl-mt3600be >/tmp/sysinfo/board_name
echo '{}' >/etc/board.json
printf "config system\n" >/etc/config/system
echo 'config interface loopback' >/etc/config/network
touch /etc/config/wireless
for m in mtkhnat mtk_warp mt_wifi_osal cfg80211; do mkdir /sys/module/"$m"; done
expect_stock() {
	if "$helper" prepare; then echo "unexpected deferral"; exit 1; fi
	test ! -e "$dir/deferred"
}
uci set 'system.@system[0].xwrt_defer_wifi=1'
uci commit system
expect_stock
mkdir /sys/module/mt_wifi
/lib/wifi/mtwifi.uc
rmdir /sys/module/mt_wifi
for d in MT7993_1_1 MT7993_1_2; do
	test "$(uci get wireless.$d.disabled)" = 1
	test "$(uci get wireless.default_$d.disabled)" = 1
done
uci set 'system.@system[0].xwrt_defer_wifi=0'
expect_stock
uci revert system
uci set wireless.MT7993_1_1.disabled=0
expect_stock
uci revert wireless
uci delete wireless.MT7993_1_2
expect_stock
uci revert wireless
uci set wireless.test=wifi-device
uci set wireless.test.type=mac80211
expect_stock
uci revert wireless
touch /tmp/.failsafe
expect_stock
rm /tmp/.failsafe
rmdir /sys/module/mtkhnat
expect_stock
mkdir /sys/module/mtkhnat
cp /etc/config/wireless /tmp/saved
"$helper" prepare
test -f "$dir/deferred"
test "$(ls "$dir/radio" | wc -l)" -eq 6
for file in /etc/modules.d/*; do
	n=$(basename "$file")
	if [ -e "$dir/radio/$n" ]; then
		test ! -e "$dir/early/$n"
		cmp "$file" "$dir/radio/$n"
	else
		cmp "$file" "$dir/early/$n"
	fi
done
test -f "$dir/early/60-warp"
test -f "$dir/early/60-mt_wifi_osal"
grep -Fxq 'mt7993 option_type=5 rro_mode=5 intr_option_set=0' "$dir/radio/66-mt7993"
/lib/wifi/mtwifi.uc
cmp /tmp/saved /etc/config/wireless
test ! -e /sys/module/mt_wifi
echo 'PASS first boot, saved disabled radios, defaults, invalid configuration and unchanged module parameters'

# Fake the module boundary. Exercise the real UCI, L1 parser, detector and
# netifd setup entry point. Stop just before DAT and hardware operations.
mv /sbin/kmodloader /sbin/kmodloader.original
cat >/sbin/kmodloader <<'EOF'
#!/bin/sh
set -eu
test "$1" = /var/run/xwrt-mtwifi/radio/
echo load >>/tmp/loads
for file in "$1"*; do
	read -r name opts <"$file"
	mkdir -p /sys/module/"$name"
	test ! -f /tmp/partial || exit 0
done
for dev in ra0 rai0; do
	mkdir -p /sys/class/net/"$dev"
	ln -sf ../../phy0 /sys/class/net/"$dev"/phy80211
done
EOF
chmod 755 /sbin/kmodloader
ucode -c -o /dev/null /lib/netifd/wireless/mtwifi.sh
grep -q 'ubus call network reload' /sbin/wifi
sed '/let phy = cur_dev ? update_radio_phy(cur_dev) : null;/a\
    print(phy || "off"); exit(0);
' /lib/netifd/wireless/mtwifi.sh >/tmp/setup.uc
setup() { ucode /tmp/setup.uc mtwifi setup MT7993_1_1 "$1"; }
test "$(setup '{"config":{"disabled":true}}')" = off
test ! -f /tmp/loads
touch /tmp/partial
if "$helper" load; then exit 1; fi
rm /tmp/partial
uci set wireless.MT7993_1_1.disabled=0
uci set wireless.default_MT7993_1_1.disabled=0
# Drive /sbin/wifi reload as well. Stub only the network object's RPC.
mkdir /tmp/stub
cat >/tmp/stub/ubus <<'EOF'
#!/bin/sh
test "$*" = "call network reload" || exit 1
exec ucode /tmp/setup.uc mtwifi setup MT7993_1_1 '{"config":{},"interfaces":[{"config":{"mode":"ap"}}]}'
EOF
chmod 755 /tmp/stub/ubus
test "$(PATH=/tmp/stub:$PATH /sbin/wifi reload)" = phy0
test "$(setup '{"config":{},"interfaces":[{"config":{"mode":"sta"}}]}')" = phy0
test "$(setup '{"config":{},"interfaces":[{"config":{"mode":"sta"}},{"config":{"mode":"ap"}}]}')" = phy0
test "$(setup '{"config":{"disabled":true}}')" = phy0
test -d /sys/module/mtkhnat
test -d /sys/module/mt7993
test "$(wc -l </tmp/loads)" -eq 2
echo 'PASS disabled setup, incomplete probe, retry, AP, STA, mixed and off without unloading'
