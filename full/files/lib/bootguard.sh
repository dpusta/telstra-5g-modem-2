# Start counter for the boot guard. Two checked 4096-byte records sit between the system (squashfs) and the settings area,
# so a factory reset or a reformat of the settings never touches them. Needs: BG_DEV (the system partition's device).
BG_MAX=3
bg_init() { # finds the records from the squashfs header: they are the two 4 KiB blocks 16 and 8 KiB before the settings area
	[ "$(hexdump -v -n 4 -e '1/1 "%02x"' "$BG_DEV" 2>/dev/null)" = 68737173 ] || return 1
	bg_u=$(hexdump -v -s 40 -n 4 -e '1/4 "%u"' "$BG_DEV" 2>/dev/null)
	case "$bg_u" in ''|*[!0-9]*) return 1;; esac
	[ "$bg_u" -gt 1000000 ] || return 1
	bg_off=$(( (bg_u + 65535) / 65536 * 65536 ))
	BG_A=$(( (bg_off - 16384) / 4096 )); BG_B=$(( (bg_off - 8192) / 4096 ))
	[ $(( BG_A * 4096 )) -ge "$bg_u" ]
}
bg_get1() { # block -> number, or nothing if the record is not valid
	bg_r=$(dd if="$BG_DEV" bs=4096 skip="$1" count=1 iflag=direct 2>/dev/null | head -c 11)
	case "$bg_r" in "TGUARD1 "[0-8]" "[1-9]) ;; *) return;; esac
	bg_n=${bg_r#TGUARD1 }; bg_c=${bg_n#* }; bg_n=${bg_n% *}
	[ $(( bg_n + bg_c )) = 9 ] && echo "$bg_n"
}
bg_read() { # the higher valid number; "bad" if neither record is valid
	bg_x=$(bg_get1 "$BG_A"); bg_y=$(bg_get1 "$BG_B")
	if [ -n "$bg_x" ] && [ -n "$bg_y" ]; then [ "$bg_x" -ge "$bg_y" ] && echo "$bg_x" || echo "$bg_y"
	else echo "${bg_x:-${bg_y:-bad}}"; fi
}
bg_write() { # write one record, read it back from storage, then the other
	case "$1" in [0-8]) ;; *) return 1;; esac
	for bg_b in "$BG_A" "$BG_B"; do
		printf '%-4096s' "TGUARD1 $1 $((9 - $1))" | dd of="$BG_DEV" bs=4096 seek="$bg_b" count=1 iflag=fullblock oflag=direct conv=notrunc,fsync 2>/dev/null || return 1
		[ "$(bg_get1 "$bg_b")" = "$1" ] || return 1
	done
}
