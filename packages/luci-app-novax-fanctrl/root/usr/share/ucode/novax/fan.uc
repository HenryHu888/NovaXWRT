'use strict';

import { access, glob, popen, readfile, writefile } from 'fs';
import { cursor } from 'uci';

export const defaults = {
	enabled: true, mode: 'auto', start_temp: 52, mid_temp: 62, wall_temp: 74,
	critical_temp: 82, hysteresis: 3, start_percent: 25, mid_percent: 55,
	max_percent: 100, manual_percent: 40, poll_interval: 2
};

function number(v) {
	return match(`${v}`, /^[0-9]{1,7}$/) ? int(v, 10) : null;
}

export function settings(raw) {
	let cfg = {
		enabled: !(raw.enabled === false || raw.enabled === 0 || raw.enabled === '0'),
		mode: raw.mode == 'manual' ? 'manual' : 'auto'
	};
	function limit(name, low, high) {
		cfg[name] = min(high, max(low, number(raw[name]) ?? defaults[name]));
	}
	limit('start_temp', 35, 80);
	limit('mid_temp', max(40, cfg.start_temp + 3), 90);
	limit('wall_temp', max(45, cfg.mid_temp + 3), 95);
	limit('critical_temp', max(55, cfg.wall_temp + 3), 105);
	limit('hysteresis', 1, 10);
	limit('start_percent', 5, 100);
	limit('mid_percent', max(10, cfg.start_percent), 100);
	limit('max_percent', max(20, cfg.mid_percent), 100);
	limit('manual_percent', 0, 100);
	limit('poll_interval', 1, 30);
	return cfg;
}

export function config() {
	let cur = cursor();
	return settings(cur.get_all('fanctrl', 'globals') || {});
}

function value(path) {
	return trim(readfile(path, 128) || '');
}

function temp(path) {
	let n = number(value(path));
	if (n == null || n <= 0 || n > 150000) return null;
	let c = n >= 1000 ? int(n / 1000) : n;
	return c <= 150 ? c : null;
}

function hotter(current, sample) {
	return sample != null && (current == null || sample > current) ? sample : current;
}

function radio_temp() {
	let highest = null;
	if (!access('/usr/sbin/mwctl', 'x') || !length(glob('/sys/class/net/ra*'))) return null;
	// One shared deadline for all SDK interfaces on boards without hwmon.
	let p = popen("timeout -k 1 1 sh -c 'for n in ra0 rai0 rax0 ray0; do [ ! -e /sys/class/net/$n ] || mwctl $n stat; done' 2>/dev/null", 'r');
	if (!p) return null;
	let text = p.read('all') || '';
	p.close();
	for (let m in match(text, /CurrentTemperature[^0-9\n-]*([0-9]{1,3})\b/g) || [])
		if (int(m[1]) > 0 && int(m[1]) < 150)
			highest = hotter(highest, int(m[1]));
	return highest;
}

// Discover hotplugged sensors without caching a reused hwmon index.
export function sample(critical) {
	let cpu = null, wifi = null, phy = null, other = null, rpm = null, fan = null, cooling = null;
	for (let dir in glob('/sys/class/thermal/thermal_zone*')) {
		let kind = lc(value(dir + '/type'));
		let n = temp(dir + '/temp');
		if (match(kind, /wifi|wlan|mt799/)) wifi = hotter(wifi, n);
		else if (match(kind, /phy|eth|2p5g/)) phy = hotter(phy, n);
		else if (match(kind, /cpu|soc|lvts|mt798/)) cpu = hotter(cpu, n);
		else other = hotter(other, n);
	}
	for (let dir in glob('/sys/class/hwmon/hwmon*')) {
		let kind = lc(value(dir + '/name'));
		if (match(kind, /fan/) && access(dir + '/pwm1', 'w') && !fan) {
			fan = dir + '/pwm1';
			rpm = number(value(dir + '/fan1_input'));
		}
		let radio = match(kind, /mt799|mtk_hwifi|mt_wifi|^rai?0$/);
		if (!radio && !match(kind, /phy|mdio|2p5g|mt798|en8811|airoha|aeon|eth|gmac/)) continue;
		for (let path in glob(dir + '/temp*_input')) {
			if (radio) wifi = hotter(wifi, temp(path));
			else phy = hotter(phy, temp(path));
		}
	}
	for (let dir in glob('/sys/class/thermal/cooling_device*')) {
		if (!match(lc(value(dir + '/type')), /fan/) || !access(dir + '/cur_state', 'w')) continue;
		let limit = number(value(dir + '/max_state'));
		if (limit > 0) {
			cooling = { path: dir + '/cur_state', limit };
			break;
		}
	}
	if (rpm == null) rpm = number(value('/proc/gl-hw-info/fan_speed'));
	if (rpm == null) {
		for (let path in glob('/sys/class/hwmon/hwmon*/fan*_input'))
			rpm = hotter(rpm, number(value(path)));
	}
	let hottest = hotter(hotter(cpu, phy), other);
	if (wifi == null && critical && cpu != null && hottest < critical)
		wifi = radio_temp();
	return {
		fan, cooling, rpm,
		cpu_temp: cpu, wifi_temp: wifi, phy_temp: phy,
		max_temp: hotter(hottest, wifi)
	};
}

export function output(sensor, percent) {
	let channels = [];
	if (sensor.fan) push(channels, { path: sensor.fan, limit: 255 });
	if (sensor.cooling) push(channels, sensor.cooling);
	for (let ch in channels) {
		let current = number(value(ch.path));
		if (percent != null) {
			let target = int((min(100, max(0, percent)) * ch.limit + 99) / 100);
			if (current !== target) {
				let data = `${target}\n`;
				if (writefile(ch.path, data) != length(data)) continue;
				current = number(value(ch.path));
				if (current !== target) continue;
			}
		}
		if (current != null && current <= ch.limit)
			return int(current * 100 / ch.limit);
	}
	return null;
}

export function control(cfg, sensor, active) {
	if (sensor.cpu_temp == null) return { status: 'safe_sensor_error', target_percent: 100 };
	let t = sensor.max_temp;
	if (t >= cfg.critical_temp) return { status: 'safe_critical', target_percent: 100 };
	if (cfg.mode == 'manual') return { status: 'manual', target_percent: min(cfg.manual_percent, cfg.max_percent) };
	let duty = 0;
	if (t >= cfg.wall_temp) duty = cfg.max_percent;
	else if (t >= cfg.mid_temp)
		duty = cfg.mid_percent + int((cfg.max_percent - cfg.mid_percent) * (t - cfg.mid_temp) / (cfg.wall_temp - cfg.mid_temp));
	else if (t >= cfg.start_temp)
		duty = cfg.start_percent + int((cfg.mid_percent - cfg.start_percent) * (t - cfg.start_temp) / (cfg.mid_temp - cfg.start_temp));
	else if (active && t >= cfg.start_temp - cfg.hysteresis)
		duty = cfg.start_percent;
	return { status: 'auto', target_percent: duty };
}
