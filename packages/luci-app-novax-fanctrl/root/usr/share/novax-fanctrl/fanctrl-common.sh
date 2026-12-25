#!/bin/sh

CONFIG_NAME="fanctrl"
CONFIG_SECTION="globals"
RUN_DIR="/var/run/fanctrl"
PID_FILE="$RUN_DIR/daemon.pid"
STATE_FILE="$RUN_DIR/state"

DEFAULT_ENABLED=1
DEFAULT_MODE="auto"
DEFAULT_START_TEMP=55
DEFAULT_MID_TEMP=65
DEFAULT_WALL_TEMP=76
DEFAULT_CRITICAL_TEMP=85
DEFAULT_HYSTERESIS=3
DEFAULT_START_PERCENT=20
DEFAULT_MID_PERCENT=45
DEFAULT_MAX_PERCENT=100
DEFAULT_MANUAL_PERCENT=40
DEFAULT_POLL_INTERVAL=2

ensure_run_dir() {
	mkdir -p "$RUN_DIR"
	chmod 0755 "$RUN_DIR" 2>/dev/null || true
}

read_first_line() {
	[ -r "$1" ] || return 1
	sed -n '1p' "$1" 2>/dev/null
}

is_uint() {
	case "$1" in
		''|*[!0-9]*) return 1 ;;
		*) return 0 ;;
	esac
}

clamp_int() {
	local value="$1" min="$2" max="$3"
	is_uint "$value" || value="$min"
	[ "$value" -lt "$min" ] && value="$min"
	[ "$value" -gt "$max" ] && value="$max"
	printf '%s\n' "$value"
}

load_config() {
	. /lib/functions.sh
	config_load "$CONFIG_NAME"
	config_get enabled        "$CONFIG_SECTION" enabled        "$DEFAULT_ENABLED"
	config_get mode           "$CONFIG_SECTION" mode           "$DEFAULT_MODE"
	config_get start_temp     "$CONFIG_SECTION" start_temp     "$DEFAULT_START_TEMP"
	config_get mid_temp       "$CONFIG_SECTION" mid_temp       "$DEFAULT_MID_TEMP"
	config_get wall_temp      "$CONFIG_SECTION" wall_temp      "$DEFAULT_WALL_TEMP"
	config_get critical_temp  "$CONFIG_SECTION" critical_temp  "$DEFAULT_CRITICAL_TEMP"
	config_get hysteresis     "$CONFIG_SECTION" hysteresis     "$DEFAULT_HYSTERESIS"
	config_get start_percent  "$CONFIG_SECTION" start_percent  "$DEFAULT_START_PERCENT"
	config_get mid_percent    "$CONFIG_SECTION" mid_percent    "$DEFAULT_MID_PERCENT"
	config_get max_percent    "$CONFIG_SECTION" max_percent    "$DEFAULT_MAX_PERCENT"
	config_get manual_percent "$CONFIG_SECTION" manual_percent "$DEFAULT_MANUAL_PERCENT"
	config_get poll_interval  "$CONFIG_SECTION" poll_interval  "$DEFAULT_POLL_INTERVAL"

	enabled="$(clamp_int "$enabled" 0 1)"
	case "$mode" in auto|manual) ;; *) mode="$DEFAULT_MODE" ;; esac
	start_temp="$(clamp_int "$start_temp" 35 80)"
	mid_temp="$(clamp_int "$mid_temp" 40 90)"
	wall_temp="$(clamp_int "$wall_temp" 45 95)"
	critical_temp="$(clamp_int "$critical_temp" 55 105)"
	hysteresis="$(clamp_int "$hysteresis" 1 10)"
	start_percent="$(clamp_int "$start_percent" 5 100)"
	mid_percent="$(clamp_int "$mid_percent" 10 100)"
	max_percent="$(clamp_int "$max_percent" 20 100)"
	manual_percent="$(clamp_int "$manual_percent" 0 100)"
	poll_interval="$(clamp_int "$poll_interval" 1 30)"

	[ "$mid_temp" -lt $((start_temp + 3)) ] && mid_temp=$((start_temp + 3))
	[ "$wall_temp" -lt $((mid_temp + 3)) ] && wall_temp=$((mid_temp + 3))
	[ "$critical_temp" -lt $((wall_temp + 3)) ] && critical_temp=$((wall_temp + 3))
	[ "$mid_percent" -lt "$start_percent" ] && mid_percent="$start_percent"
	[ "$max_percent" -lt "$mid_percent" ] && max_percent="$mid_percent"
}

_raw_to_c() {
	local raw="$1"
	is_uint "$raw" || return 1
	[ "$raw" -gt 150000 ] && return 1
	if [ "$raw" -ge 1000 ]; then
		printf '%s\n' $((raw / 1000))
	else
		printf '%s\n' "$raw"
	fi
}

_fc_read_hwmon_name() {
	local d
	for d in /sys/class/hwmon/hwmon*; do
		[ -d "$d" ] || continue
		[ "$(read_first_line "$d/name")" = "$1" ] && { printf '%s\n' "$d"; return 0; }
	done
	return 1
}

_fc_read_thermal_type() {
	local d
	for d in /sys/class/thermal/thermal_zone*; do
		[ -d "$d" ] || continue
		[ "$(read_first_line "$d/type")" = "$1" ] && { printf '%s\n' "$d"; return 0; }
	done
	return 1
}

read_cpu_temp_c() {
	local z typ raw cval max_val=""
	for z in /sys/class/thermal/thermal_zone*; do
		[ -r "$z/temp" ] || continue
		typ="$(read_first_line "$z/type" 2>/dev/null || true)"
		case "$typ" in
			*wifi*|*wlan*|*mt799*|*phy*|*eth*) continue ;;
		esac
		raw="$(read_first_line "$z/temp" 2>/dev/null || true)"
		cval="$(_raw_to_c "$raw" 2>/dev/null || true)"
		is_uint "$cval" || continue
		if [ -z "$max_val" ] || [ "$cval" -gt "$max_val" ]; then
			max_val="$cval"
		fi
	done
	[ -n "$max_val" ] || return 1
	printf '%s\n' "$max_val"
}

_wifi_temp_by_mwctl() {
	local ifname="$1" temp
	command -v mwctl >/dev/null 2>&1 || return 1
	[ -e "/sys/class/net/$ifname" ] || return 1
	temp="$(mwctl "$ifname" stat 2>/dev/null | awk '/CurrentTemperature/ {print $3; exit}')"
	is_uint "$temp" && [ "$temp" -gt 0 ] && [ "$temp" -lt 150 ] && { printf '%s\n' "$temp"; return 0; }
	return 1
}

read_wifi_temp_c() {
	local d name p raw cval ifname max_val=""
	for d in /sys/class/hwmon/hwmon*; do
		[ -d "$d" ] || continue
		name="$(read_first_line "$d/name" 2>/dev/null || true)"
		case "$name" in
			*mt799*|*MT799*|*mtk_hwifi*|*mt_wifi*|ra0|rai0)
				for p in "$d"/temp*_input; do
					[ -r "$p" ] || continue
					raw="$(read_first_line "$p" 2>/dev/null || true)"
					cval="$(_raw_to_c "$raw" 2>/dev/null || true)"
					is_uint "$cval" || continue
					if [ -z "$max_val" ] || [ "$cval" -gt "$max_val" ]; then max_val="$cval"; fi
				done
				;;
		esac
	done
	if [ -z "$max_val" ]; then
		for ifname in ra0 rai0 rax0 ray0; do
			cval="$(_wifi_temp_by_mwctl "$ifname" 2>/dev/null || true)"
			is_uint "$cval" || continue
			if [ -z "$max_val" ] || [ "$cval" -gt "$max_val" ]; then max_val="$cval"; fi
		done
	fi
	[ -n "$max_val" ] || return 1
	printf '%s\n' "$max_val"
}

read_phy_temp_c() {
	local d name p raw cval max_val=""
	for d in /sys/class/hwmon/hwmon*; do
		[ -d "$d" ] || continue
		name="$(read_first_line "$d/name" 2>/dev/null || true)"
		case "$name" in
			*phy*|*mdio*|*2p5g*|*mt798*|*en8811*|*airoha*|*aeon*|*eth*|*gmac*)
				for p in "$d"/temp*_input; do
					[ -r "$p" ] || continue
					raw="$(read_first_line "$p" 2>/dev/null || true)"
					cval="$(_raw_to_c "$raw" 2>/dev/null || true)"
					is_uint "$cval" || continue
					if [ -z "$max_val" ] || [ "$cval" -gt "$max_val" ]; then max_val="$cval"; fi
				done
				;;
		esac
	done
	if [ -z "$max_val" ]; then
		for d in /sys/class/thermal/thermal_zone*; do
			[ -r "$d/temp" ] || continue
			name="$(read_first_line "$d/type" 2>/dev/null || true)"
			case "$name" in
				*phy*|*eth*|*2p5g*)
					raw="$(read_first_line "$d/temp" 2>/dev/null || true)"
					cval="$(_raw_to_c "$raw" 2>/dev/null || true)"
					is_uint "$cval" || continue
					if [ -z "$max_val" ] || [ "$cval" -gt "$max_val" ]; then max_val="$cval"; fi
					;;
			esac
		done
	fi
	[ -n "$max_val" ] || return 1
	printf '%s\n' "$max_val"
}

get_hwmon_dir() {
	local d name
	for d in /sys/class/hwmon/hwmon*; do
		[ -d "$d" ] || continue
		name="$(read_first_line "$d/name" 2>/dev/null || true)"
		case "$name" in
			pwmfan|pwm-fan|*fan*)
				[ -w "$d/pwm1" ] && { printf '%s\n' "$d"; return 0; }
				;;
		esac
	done
	for d in /sys/class/hwmon/hwmon*; do
		[ -d "$d" ] || continue
		[ -w "$d/pwm1" ] && { printf '%s\n' "$d"; return 0; }
	done
	return 1
}

get_cooling_device() {
	local dev typ
	for dev in /sys/class/thermal/cooling_device*; do
		[ -d "$dev" ] || continue
		typ="$(read_first_line "$dev/type" 2>/dev/null || true)"
		case "$typ" in
			pwm-fan|pwmfan|*fan*)
				[ -w "$dev/cur_state" ] && { printf '%s\n' "$dev"; return 0; }
				;;
		esac
	done
	return 1
}

read_pwm_percent() {
	local cooling="$1" hwmon state max
	hwmon="$(get_hwmon_dir || true)"
	if [ -n "$hwmon" ] && [ -r "$hwmon/pwm1" ]; then
		state="$(read_first_line "$hwmon/pwm1" 2>/dev/null || echo 0)"
		is_uint "$state" || state=0
		printf '%s\n' $((state * 100 / 255))
		return 0
	fi
	if [ -n "$cooling" ] && [ -r "$cooling/cur_state" ]; then
		state="$(read_first_line "$cooling/cur_state" 2>/dev/null || echo 0)"
		max="$(read_first_line "$cooling/max_state" 2>/dev/null || echo 255)"
		is_uint "$state" || state=0
		is_uint "$max" || max=255
		[ "$max" -le 0 ] && max=255
		printf '%s\n' $((state * 100 / max))
		return 0
	fi
	printf '0\n'
}

read_rpm() {
	local hwmon="$1" rpm f d
	if [ -n "$hwmon" ] && [ -r "$hwmon/fan1_input" ]; then
		rpm="$(read_first_line "$hwmon/fan1_input" 2>/dev/null || echo 0)"
		is_uint "$rpm" || rpm=0
		printf '%s\n' "$rpm"
		return 0
	fi
	if [ -r /proc/gl-hw-info/fan_speed ]; then
		rpm="$(read_first_line /proc/gl-hw-info/fan_speed 2>/dev/null || echo 0)"
		is_uint "$rpm" || rpm=0
		printf '%s\n' "$rpm"
		return 0
	fi
	for d in /sys/class/hwmon/hwmon*; do
		[ -d "$d" ] || continue
		for f in "$d"/fan*_input; do
			[ -r "$f" ] || continue
			rpm="$(read_first_line "$f" 2>/dev/null || echo 0)"
			is_uint "$rpm" || rpm=0
			[ "$rpm" -gt 0 ] && { printf '%s\n' "$rpm"; return 0; }
		done
	done
	printf '0\n'
}

write_pwm_percent() {
	local cooling="$1" percent="$2" hwmon state max_state
	percent="$(clamp_int "$percent" 0 100)"
	hwmon="$(get_hwmon_dir || true)"
	if [ -n "$hwmon" ] && [ -w "$hwmon/pwm1" ]; then
		[ -w "$hwmon/pwm1_enable" ] && printf '1\n' > "$hwmon/pwm1_enable" 2>/dev/null || true
		state=$((percent * 255 / 100))
		[ "$percent" -gt 0 ] && [ "$state" -lt 1 ] && state=1
		printf '%s\n' "$state" > "$hwmon/pwm1" 2>/dev/null && return 0
	fi
	if [ -n "$cooling" ] && [ -w "$cooling/cur_state" ]; then
		max_state="$(read_first_line "$cooling/max_state" 2>/dev/null || echo 255)"
		is_uint "$max_state" || max_state=255
		[ "$max_state" -le 0 ] && max_state=255
		if [ "$percent" -eq 0 ]; then
			state=0
		else
			state=$((percent * max_state / 100))
			[ "$state" -lt 1 ] && state=1
			[ "$state" -gt "$max_state" ] && state="$max_state"
		fi
		printf '%s\n' "$state" > "$cooling/cur_state" 2>/dev/null && return 0
	fi
	return 1
}

status_write() {
	ensure_run_dir
	printf '%s\n' "$1" > "$STATE_FILE"
}

_zone_is_fan_only() {
	local zone="$1" cdev typ has_fan=0 has_cpu=0
	for cdev in "$zone"/cdev*; do
		[ -d "$cdev" ] || continue
		typ="$(read_first_line "$cdev/type" 2>/dev/null || true)"
		case "$typ" in
			*cpufreq*|*cpu*|*processor*) has_cpu=1 ;;
			pwm-fan|pwmfan|*fan*) has_fan=1 ;;
		esac
	done
	[ "$has_fan" -eq 1 ] && [ "$has_cpu" -eq 0 ]
}

stop_thermal_governor() {
	local zone hwmon pol saved_file="$RUN_DIR/saved_policies"
	ensure_run_dir
	# NEVER set CPU thermal_zone to user_space; preserve kernel 117C hardware throttle!
	hwmon="$(get_hwmon_dir || true)"
	if [ -n "$hwmon" ] && [ -w "$hwmon/pwm1_enable" ]; then
		if [ ! -f "$RUN_DIR/saved_pwm1_enable" ] && [ -r "$hwmon/pwm1_enable" ]; then
			read_first_line "$hwmon/pwm1_enable" > "$RUN_DIR/saved_pwm1_enable" 2>/dev/null || true
		fi
		printf '1\n' > "$hwmon/pwm1_enable" 2>/dev/null || true
	fi
	for zone in /sys/class/thermal/thermal_zone*; do
		[ -d "$zone" ] || continue
		_zone_is_fan_only "$zone" || continue
		if [ -w "$zone/policy" ]; then
			pol="$(read_first_line "$zone/policy" 2>/dev/null || true)"
			if [ -n "$pol" ] && [ "$pol" != "user_space" ]; then
				grep -q "^${zone}=" "$saved_file" 2>/dev/null || printf '%s=%s\n' "$zone" "$pol" >> "$saved_file"
			fi
			printf 'user_space\n' > "$zone/policy" 2>/dev/null || true
		fi
	done
}

restore_thermal_governor() {
	local zone hwmon pol saved_file="$RUN_DIR/saved_policies"
	if [ -f "$saved_file" ]; then
		while IFS='=' read -r zone pol; do
			[ -n "$zone" ] && [ -n "$pol" ] && [ -w "$zone/policy" ] && \
				printf '%s\n' "$pol" > "$zone/policy" 2>/dev/null || true
		done < "$saved_file"
		rm -f "$saved_file"
	fi
	hwmon="$(get_hwmon_dir || true)"
	if [ -n "$hwmon" ] && [ -w "$hwmon/pwm1_enable" ]; then
		pol="2"
		[ -r "$RUN_DIR/saved_pwm1_enable" ] && pol="$(read_first_line "$RUN_DIR/saved_pwm1_enable" 2>/dev/null || echo 2)"
		is_uint "$pol" || pol="2"
		printf '%s\n' "$pol" > "$hwmon/pwm1_enable" 2>/dev/null || true
		rm -f "$RUN_DIR/saved_pwm1_enable"
	fi
}
