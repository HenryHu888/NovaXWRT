#!/bin/sh
# Kconfig silently discards unknown symbols and unmet dependencies.
set -eu
test -s "$1" && test -s "$2" || exit 1
awk '
	FILENAME == ARGV[1] {
		resolved[$0] = 1
		if (/^CONFIG_PACKAGE_.*fullcone.*=y$/) {
			print "Unexpected fullcone package: " $0
			bad = 1
		}
		next
	}
	/^(# )?CONFIG_/ && !($0 in resolved) {
		print "Missing or overridden setting: " $0
		bad = 1
	}
	END { exit bad ? 1 : 0 }
' "$2" "$1" >&2
