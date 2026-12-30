#!/usr/bin/env bash
# Use the image's UCI accessors and init script without starting a service.
set -e
IPKG_INSTROOT=${1:?image root required}
. "$IPKG_INSTROOT/lib/functions.sh"
. "$IPKG_INSTROOT/etc/init.d/ddns-go"

config_load() { :; }
YAML=/dev/null
touch() { :; }
chown() { :; }
procd_open_instance() { :; }
procd_set_param() { :; }
procd_close_instance() { :; }
procd_append_param() {
	if [[ $1 == command && $2 == -dns ]]; then resolvers+=("$3"); fi
}

check() (
	CONFIG_config_enabled=1
	unset CONFIG_config_dns
	if (( $# > 1 )); then CONFIG_config_dns=$2; fi
	resolvers=()
	start_service
	[[ ${#resolvers[@]} == 1 && ${resolvers[0]} == "$1" ]]
)
check 127.0.0.1
check 127.0.0.1 ''
check 192.0.2.53 192.0.2.53
check fd00::53 fd00::53
echo 'PASS DDNS-Go resolver for missing, empty, IPv4 and IPv6 settings'
