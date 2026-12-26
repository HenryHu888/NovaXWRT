#!/bin/sh
# Isolated chroot only. sysfs is an empty directory in this mount namespace.
set -eu
[ "$$" = 1 ] && [ ! -e /sys/class ] && [ -z "$(ip route show default)" ] || exit 2
export PATH=/bin:/sbin:/usr/bin:/usr/sbin
cpu=/sys/class/thermal/thermal_zone0
wifi=/sys/class/hwmon/hwmon1
phy=/sys/class/hwmon/hwmon2
fan=/sys/class/hwmon/hwmon3
cool=/sys/class/thermal/cooling_device1
mkdir -p "$cpu" "$wifi" "$phy" "$fan" /tmp/run/ubus /tmp/.uci /tmp/lock
echo cpu-thermal >"$cpu/type"
echo 51000 >"$cpu/temp"
echo mt7993 >"$wifi/name"
echo 42000 >"$wifi/temp1_input"
echo 47000 >"$wifi/temp2_input"
echo phy >"$phy/name"
echo 48000 >"$phy/temp1_input"
echo pwm-fan >"$fan/name"
echo 1800 >"$fan/fan1_input"
echo 220 >"$fan/pwm1"

ucode -e '
import { config, control, defaults, settings } from "novax.fan";
let cfg = config();
for (let k, v in defaults) assert(cfg[k] === v, k);
let bad = settings({ start_temp: 80, mid_temp: 50, wall_temp: 45, critical_temp: 55, start_percent: 90, max_percent: 40 });
assert(bad.mid_temp == 83 && bad.wall_temp == 86 && bad.critical_temp == 89);
assert(bad.mid_percent == 90 && bad.max_percent == 90);
let previous = 0;
for (let t = 1; t <= 150; t++) {
	let duty = control(cfg, { cpu_temp: t, max_temp: t }, false).target_percent;
	assert(duty >= previous && duty <= 100);
	previous = duty;
}
'
echo 'PASS curve defaults, limits and monotonic interpolation'

# Only procd is replaced. Exercise the packaged daemon, rpcd and UCI methods.
printf '#!/bin/sh\ntest "$1" = reload\n' >/etc/init.d/fanctrl
ubusd >/tmp/bus.log 2>&1 &
sleep 1
rpcd >/tmp/rpc.log 2>&1 &
sleep 1
service=luci.novax_fanctrl
ubus list | grep -qx "$service" || { cat /tmp/rpc.log; exit 1; }
status() { ubus call "$service" status | jsonfilter -e "@.$1"; }
test "$(status running)" = false
uci set fanctrl.globals.poll_interval=1
uci commit fanctrl
state=/var/run/fanctrl/state
start() { /usr/sbin/fanctrl-daemon >/tmp/fan.log 2>&1 & pid=$!; }
stop() {
	kill -TERM "$pid"
	wait "$pid"
	test ! -e "$state"
}
await_state() {
	for attempt in $(seq 1 80); do
		kill -0 "$pid" 2>/dev/null || break
		if [ -s "$state" ] && [ "$(jsonfilter -i "$state" -e '@.status')" = "$1" ] &&
		   [ "$(jsonfilter -i "$state" -e '@.target_percent')" = "$2" ]; then return 0; fi
		ucode -e 'sleep(100)'
	done
	echo "expected $1 $2"
	cat /tmp/fan.log "$state" || true
	exit 1
}
start
await_state auto 0
test "$(status running)" = true
test "$(status rpm)" = 1800
test "$(cat "$fan/pwm1")" = 0
echo 52000 >"$cpu/temp"
await_state auto 25
echo 49000 >"$cpu/temp"
sleep 2
await_state auto 25
test "$(status cpu_temp)" = 49
echo 48000 >"$cpu/temp"
await_state auto 0
echo 62000 >"$wifi/temp2_input"
await_state auto 55
echo 74000 >"$phy/temp1_input"
await_state auto 100
test "$(status max_temp)" = 74
stop
test "$(cat "$fan/pwm1")" = 255
echo 'PASS live telemetry, hysteresis, hottest sensor and safe termination'

ubus call "$service" set_config '{"enabled":true,"mode":"manual","manual_percent":40,"poll_interval":1}' |
	jsonfilter -e '@.ok' | grep -qx true
test "$(uci get fanctrl.globals.mode)" = manual
start
await_state manual 40
test "$(cat "$fan/pwm1")" = 102
echo 0 >"$fan/fan1_input"
await_state safe_stall 100
test "$(cat "$fan/pwm1")" = 255
echo 3000 >"$fan/fan1_input"
await_state manual 40
rm "$fan/fan1_input"
sleep 4
await_state manual 40
test "$(cat "$fan/pwm1")" = 102
echo 'PASS zero RPM under power, recovery and optional tachometer'
echo 82000 >"$wifi/temp1_input"
await_state safe_critical 100
test "$(cat "$fan/pwm1")" = 255
echo 42000 >"$wifi/temp1_input"
mkdir -p /sys/class/thermal/thermal_zone1
echo pmic > /sys/class/thermal/thermal_zone1/type
echo 44000 > /sys/class/thermal/thermal_zone1/temp
echo invalid >"$cpu/temp"
await_state safe_sensor_error 100
echo 0 >"$cpu/temp"
sleep 2
await_state safe_sensor_error 100
rm "$cpu/temp"
sleep 2
await_state safe_sensor_error 100
echo 51000 >"$cpu/temp"
await_state manual 40
rm "$wifi"/temp*_input
mkdir -p /sys/class/net/ra0 /sys/class/net/rai0
cat >/usr/sbin/mwctl <<'MWCTL'
#!/bin/sh
case "$1" in
	ra0) echo 'CurrentTemperature = 50' ;;
	rai0) echo 'CurrentTemperature = 84' ;;
esac
MWCTL
chmod +x /usr/sbin/mwctl
await_state safe_critical 100
test "$(status wifi_temp)" = 84
rmdir /sys/class/net/ra0 /sys/class/net/rai0
await_state manual 40
mkdir -p "$cool"
echo pwm-fan >"$cool/type"
echo 4 >"$cool/max_state"
echo 0 >"$cool/cur_state"
rm "$fan/pwm1"
sleep 2
test "$(cat "$cool/cur_state")" = 2
stop
test "$(cat "$cool/cur_state")" = 4
test "$(status running)" = false
echo 'PASS manual duty, critical override, invalid and absent sensors, recovery and cooling device fallback'
