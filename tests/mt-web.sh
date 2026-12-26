#!/bin/sh
# Exercise the packaged init script and server in the isolated MT root.
set -eu
[ "$$" = 1 ] && [ ! -e /sys/class ] && [ -f /etc/xwrt_version ] && [ -z "$(ip route show default)" ] || exit 2
export PATH=/bin:/sbin:/usr/bin:/usr/sbin
umask 022
mkdir -p /tmp/.uci /tmp/run /var/etc
printf "config interface 'lan'\n\toption ipaddr '10.0.0.1'\n" >/etc/config/network
test "$(uci get uhttpd.main.redirect_https)" = 1
test ! -e /etc/uhttpd.key
test ! -e /etc/uhttpd.crt

# Capture procd's argv without shell expansion.
(
	set +eu
	. /lib/functions.sh
	. /etc/init.d/uhttpd
	procd_open_instance() { :; }
	procd_close_instance() { :; }
	procd_append_param() {
		[ "$1" = command ] || return 0
		shift
		printf '%s\n' "$@" >>/tmp/argv
	}
	procd_set_param() { procd_append_param "$@"; }
	config_load uhttpd
	(export PX5G_BIN=/missing OPENSSL_BIN=/missing; start_instance main) && exit 1
	[ ! -e /tmp/argv ] || exit 1
	start_instance main
) >/tmp/init.log 2>&1
ucode -e 'let key = require("fs").lstat("/etc/uhttpd.key"); assert(key.type == "file" && (key.mode & 07777) == 0600);'
openssl x509 -inform DER -in /etc/uhttpd.crt -out /tmp/router.pem
set --
while IFS= read -r arg; do set -- "$@" "$arg"; done </tmp/argv
test "$1" = /usr/sbin/uhttpd
"$@" >/tmp/server.log 2>&1 &
server=$!
sleep 1
kill -0 "$server"
test "$(curl --noproxy '*' -sS -o /dev/null -w '%{http_code} %{redirect_url}' http://127.0.0.1/cgi-bin/luci/)" = '307 https://127.0.0.1/cgi-bin/luci/'
for host in xwrt.lan xwrt 10.0.0.1; do
	curl --noproxy '*' -fsS --cacert /tmp/router.pem --resolve "$host:443:127.0.0.1" \
		"https://$host/luci-static/vantage/logo.svg" | cmp - /www/luci-static/vantage/logo.svg
done
if curl --noproxy '*' -s --cacert /tmp/router.pem --resolve unrelated.test:443:127.0.0.1 \
	https://unrelated.test/luci-static/vantage/logo.svg -o /dev/null; then exit 1; fi
echo 'PASS MT fail-closed startup, HTTPS redirect, local certificate and three hostnames'

fetch() { curl --noproxy '*' -sS --max-time 10 --cacert /tmp/router.pem --resolve xwrt.lan:443:127.0.0.1 "$@"; }
etag() { awk 'tolower($1) == "etag:" { sub("\r", "", $2); print $2 }' /tmp/headers; }
version="$(cat /etc/xwrt_version)-$(ucode -e 'print(require("fs").stat("/lib/apk/db/installed").mtime)')"
find /www/luci-static -type f \( -name '*.css.gz' -o -name '*.js.gz' \) >/tmp/assets
test -s /tmp/assets
count=0
total=0
packed=0
while read -r path; do
	orig=${path%.gz}
	url="https://xwrt.lan${orig#/www}?v=$version"
	fetch -f -H 'Accept-Encoding: br, gzip, zstd' -D /tmp/headers -o /tmp/file "$url"
	grep -qi '^Content-Encoding: gzip' /tmp/headers
	grep -qi '^Vary: Accept-Encoding' /tmp/headers
	cmp "$path" /tmp/file
	gzip -dc /tmp/file | cmp - "$orig"
	compressed=$(etag)
	test -n "$compressed"
	fetch -f -H 'Accept-Encoding: gzip;q=0, identity' -D /tmp/headers -o /tmp/file "$url"
	if grep -qi '^Content-Encoding:' /tmp/headers; then exit 1; fi
	cmp "$orig" /tmp/file
	plain=$(etag)
	test -n "$plain"
	test "$plain" != "$compressed"
	test "$(fetch -H 'Accept-Encoding: gzip' -H "If-None-Match: $compressed" -w '%{http_code}' -o /dev/null "$url")" = 304
	test "$(fetch -H 'Accept-Encoding: gzip' -H "If-None-Match: $plain" -w '%{http_code}' -o /dev/null "$url")" = 200
	test "$(fetch -H 'Accept-Encoding: gzip' -I -w '%{http_code}' -o /dev/null "$url")" = 200
	total=$((total+$(wc -c < "$orig")))
	packed=$((packed+$(wc -c < "$path")))
	count=$((count+1))
done </tmp/assets
echo "PASS MT HTTPS $count assets $total bytes $packed gzip"
