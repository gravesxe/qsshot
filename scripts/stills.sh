#!/bin/sh
# qsshot: the frozen stills. Usage: stills.sh DIR
#
# DIR holds "mons" ("NAME X Y W H" per monitor, layout coordinates) and,
# optionally, "cursor" ("X Y", where the cursor was at the key press).
# The launcher (bin/qsshot) runs this detached the moment it starts, while
# Quickshell loads (freeze first); shell.qml runs it itself when it was
# started some other way. It writes:
#   c-NAME.ppm   each monitor at the key press, with the cursor (Hyprland
#                draws it into every capture)
#   n-NAME.ppm   each monitor later, with the cursor hidden
#   patch.ppm    a clean piece to lay over the cursor on c- (Hide)
#   result       "X Y W H" of patch.ppm in layout coordinates, or empty:
#                no patch, Hide then uses n-
#   done         last, once everything above is there ("failed" instead
#                if a grab failed)
#
# The patch: grabbed twice 60 ms apart around the cursor (112x112, inside
# its monitor). Still content: used only if everything that differs from
# the c- still (the cursor, a hover effect it ended) lies inside the box;
# something reaching its edge (a highlighted row) would show a seam, so
# then no patch. Moving content (a video): just the cursor's size from the
# n- still, so a small square of the video may be from a later frame.
# Patches need ImageMagick.

d=$1
[ -d "$d" ] && [ -s "$d/mons" ] || exit 1
here=$(dirname -- "$(readlink -f -- "$0" 2>/dev/null || printf '%s' "$0")")
qss_dir=$d
. "$here/cursor.sh"
trap 'qss_cursor_show' EXIT
trap 'exit 130' HUP INT TERM
fail() { : > "$d/failed"; exit 1; }
outs=$(while read -r n x y w h; do [ -n "$n" ] && printf '%s ' "$n"; done < "$d/mons")
qss_grab() {
    p=
    for o in $outs; do timeout 5 grim -t ppm -o "$o" "$d/$1-$o.ppm" & p="$p $!"; done
    wait $p
}
[ -s "$d/cursor" ] || hyprctl cursorpos 2>/dev/null | tr -d , > "$d/cursor"
qss_grab c
for o in $outs; do [ -s "$d/c-$o.ppm" ] || fail; done

box=; sbox=
cs=${HYPRCURSOR_SIZE:-${XCURSOR_SIZE:-24}}
case $cs in ''|*[!0-9]*) cs=24 ;; esac
[ "$cs" -ge 8 ] && [ "$cs" -le 256 ] || cs=24
set -- $(cat "$d/cursor" 2>/dev/null)
if [ $# -eq 2 ]; then
    cx=$1; cy=$2
    while read -r n x y w h; do
        [ -n "$n" ] && [ "$cx" -ge "$x" ] && [ "$cx" -lt $((x + w)) ] && [ "$cy" -ge "$y" ] && [ "$cy" -lt $((y + h)) ] || continue
        x1=$((cx - 40 > x ? cx - 40 : x)); y1=$((cy - 40 > y ? cy - 40 : y))
        x2=$((cx + 72 < x + w ? cx + 72 : x + w)); y2=$((cy + 72 < y + h ? cy + 72 : y + h))
        box="$x1,$y1 $((x2 - x1))x$((y2 - y1))"
        # The same box in the monitor's own still
        bmon=$n; bcrop="$((x2 - x1))x$((y2 - y1))+$((x1 - x))+$((y1 - y))"; bw=$((x2 - x1)); bh=$((y2 - y1))
        # Just the cursor (moving content): half its size up and left of
        # the hotspot, its size + 2 down and right, so any shape fits
        # (Bibata 24 arrow: -2..+16, -1..+21)
        s1=$((cx - cs / 2 > x ? cx - cs / 2 : x)); t1=$((cy - cs / 2 > y ? cy - cs / 2 : y))
        s2=$((cx + cs + 2 < x + w ? cx + cs + 2 : x + w)); t2=$((cy + cs + 2 < y + h ? cy + cs + 2 : y + h))
        sbox="$s1 $t1 $((s2 - s1)) $((t2 - t1))"; scrop="$((s2 - s1))x$((t2 - t1))+$((s1 - x))+$((t1 - y))"
    done < "$d/mons"
fi

qss_cursor_hide
qss_grab n
for o in $outs; do [ -s "$d/n-$o.ppm" ] || fail; done
moving=
if [ -n "$box" ]; then
    if timeout 2 grim -t ppm -g "$box" "$d/patch.ppm" && sleep 0.06 && timeout 2 grim -t ppm -g "$box" "$d/b2.ppm"; then
        cmp -s "$d/patch.ppm" "$d/b2.ppm" || { moving=1; box=; }
    else
        box=
    fi
    rm -f "$d/b2.ppm"
fi
qss_cursor_show
im=$(command -v magick || command -v convert) || { box=; moving=; }
if [ -n "$moving" ] && [ -n "$sbox" ] && "$im" "$d/n-$bmon.ppm" -crop "$scrop" +repage "$d/patch.ppm" 2>/dev/null; then
    box=$(printf '%s' "$sbox" | awk '{print $1 "," $2 " " $3 "x" $4}')
fi
if [ -n "$box" ] && [ -z "$moving" ]; then
    set -- $("$im" "(" "$d/c-$bmon.ppm" -crop "$bcrop" +repage ")" "$d/patch.ppm" -compose difference -composite \
        -colorspace gray -threshold 0 -format '%@' info: 2>/dev/null | tr 'x+' '  ')
    # %@ is WxH+X+Y of the differing pixels (no difference: the whole box or 0x0)
    if ! { [ $# -eq 4 ] && { [ "$1" -lt "$bw" ] || [ "$2" -lt "$bh" ]; } \
        && [ "$3" -ge 1 ] && [ "$4" -ge 1 ] && [ $(($3 + $1)) -le $((bw - 1)) ] && [ $(($4 + $2)) -le $((bh - 1)) ]; }; then
        box=
    fi
fi
printf '%s\n' "$box" | tr ',x' '  ' > "$d/result"
: > "$d/done"
