#!/bin/sh
# Compare GPT slot, partition type and both LBAs for all 128 slots. Ignore UUIDs.
# Native x86 sysupgrade may rewrite the whole disk if the layouts differ.
gpt_layout() {
	[ "$(dd if="$1" bs=8 skip=64 count=1 2>/dev/null)" = 'EFI PART' ] || return 1
	[ "$(hexdump -v -s 584 -n 16 -e '16/1 "%02x"' "$1")" = 02000000000000008000000080000000 ] || return 1
	hexdump -v -s 1024 -n 16384 -e '16/1 "%02x" "\n"' "$1" |
		awk 'NR % 8 == 1 || NR % 8 == 3 { print } END { if (NR != 1024) exit 1 }'
}

same_disk_layout() (
	. /lib/functions.sh
	. /lib/functions/system.sh
	. /lib/upgrade/common.sh
	export_bootdevice && export_partdevice disk 0 || exit 1
	[ "$(cat "/sys/class/block/$disk/queue/logical_block_size")" = 512 ] || exit 1
	busybox zcat firmware.bin 2>/dev/null | head -c 17408 > image.gpt || exit 1
	installed="$(gpt_layout "/dev/$disk")" && incoming="$(gpt_layout image.gpt)" &&
		[ -n "$installed" ] && [ "$installed" = "$incoming" ]
)
same_disk_layout
