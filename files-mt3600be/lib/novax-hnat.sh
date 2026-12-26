# MT7987 Wi-Fi and WARP both depend on mtkhnat. The hook, not module
# lifetime, controls forwarding. Only TurboACC may activate the hook.
novax_hnat_allowed() {
	[ "$(uci -q get turboacc.config.fastpath)" = mediatek_hnat ] || return 1
	case "$(uci -q get mtkhnat.global.enable)" in
		1|yes|on|true|enabled) ;;
		*) return 1 ;;
	esac
	case "$(uci -q get 'firewall.@defaults[0].flow_offloading')" in
		1|yes|on|true|enabled) return 1 ;;
	esac
	return 0
}

novax_hnat_guard() {
	local hook=/sys/kernel/debug/hnat/hook_toggle
	novax_hnat_allowed && return 0
	if [ -r "$hook" ] && [ "$(cat "$hook")" = enabled ]; then
		echo 0 > "$hook" || logger -t novax-hnat 'Unable to disable HNAT hook'
	fi
	return 1
}
