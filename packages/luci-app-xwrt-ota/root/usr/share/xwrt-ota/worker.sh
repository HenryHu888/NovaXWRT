#!/bin/sh
# Serialize requests before telling rpcd that the job was accepted.
umask 077
app=/usr/share/xwrt-ota
run=/var/run/xwrt-ota
mkdir -p "$run" && cd "$run" || exit 1
exec 9>lock
flock -n 9 || exit 1

phase() {
	printf '%s\n' "$1" > phase.new && mv -f phase.new phase || exit 1
}

clear_files() {
	rm -f ota.json ota.json.sig selected.json selected.json.new can_keep can_keep.new firmware.bin image.gpt image.meta
}

old="$(cat phase 2>/dev/null)"
case "$old" in flashing|resetting) exit 1 ;; esac
[ -s "$app/tag" ] && [ -s "$app/release.pub" ] || exit 1
if [ "$1" != check ]; then
	[ -n "$2" ] && [ "$2" = "$(sha256sum ota.json | cut -d' ' -f1)" ] || exit 1
fi
case "$1" in
	check) clear_files; phase checking ;;
	download) [ "$old" = available ] || exit 1; phase downloading ;;
	discard) clear_files; phase idle; exit 0 ;;
	keep|reset)
		[ "$old" = ready ] || exit 1
		[ "$1" = reset ] || [ -f can_keep ] || exit 1
		phase confirming
		;;
	*) exit 1 ;;
esac

# The child inherits fd 9. If the whole job is killed, status() can detect
# the abandoned phase by acquiring this same lock without waiting.
finish() {
	case "$(cat phase 2>/dev/null)" in
		checking|downloading|verifying|confirming) clear_files; phase interrupted ;;
		available|current|ready|flashing|resetting) ;;
		*) clear_files ;;
	esac
}
(
	trap finish EXIT
	trap 'exit 1' HUP INT TERM
	ucode "$app/worker.uc" "$1" "$2"
) </dev/null >/dev/null 2>&1 &
exit 0
