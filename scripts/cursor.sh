# qsshot: cursor hiding, shared by scripts/stills.sh (the frozen stills)
# and the capture pipeline in shell.qml (a live capture that can't be cut
# from the stills). POSIX sh, sourced: it only defines functions. They use
# $qss_dir for their temporary files.
# Hyprland (0.57, NVIDIA) draws the cursor into every capture, grim -c or
# not (not caused by the dynamic-cursors plugin: same with it off), so the
# cursor is made invisible around captures that must not show it: the clean
# still at start, and a live capture that can't be cut from the stills.
# cursor:invisible is global: qss_cursor_show (also in the EXIT traps) puts
# it back. Lua configs refuse "keyword", so "eval" is the fallback. Nothing
# happens if the cursor is already invisible.
# Quickshell kills its children outright on exit (no EXIT trap), so a hide
# also starts a detached guard: if the marker file is still there after 4 s
# (longer than any hide), it turns the cursor back on itself.
# The cursor leaves captures 20-500 ms after the switch (~175 ms typical;
# slower with dynamic-cursors or a moving mouse), and nothing tells when.
# So qss_cursor_hide watches a 64x64 square around the cursor (cur0 = with
# it). Still mouse: done once the 7x7 pixels at the hotspot changed and the
# square stopped changing (needing the hotspot keeps a blinking caret
# elsewhere in the square from counting). Moving mouse or moving picture:
# pixels can't tell, so it waits 1.1 s from the switch; 1.6 s at most.
# "qss_cursor_hide settle" first waits (up to 8 tries) for the square to
# stop changing, so a fading-in overlay isn't taken for the cursor leaving.
qss_cursor_hid=
qss_cursor_set() {
    [ "$(hyprctl keyword cursor:invisible "$1" 2>/dev/null)" = ok ] && return 0
    [ "$(hyprctl eval "hl.config({cursor={invisible=$1}})" 2>/dev/null)" = ok ]
}
# qss_ms: milliseconds in $qss_t (whole seconds if date has no %N)
qss_ms() { qss_t=$(date +%s%3N 2>/dev/null); case $qss_t in ''|*[!0-9]*) qss_t=$(( $(date +%s) * 1000 )) ;; esac; }
# qss_hot FILE: the 7x7 pixels at the hotspot of a 64x64 PPM square
qss_hot() {
    qss_r=0; qss_y0=$((qss_hy > 0 ? qss_hy - 1 : 0)); qss_x0=$((qss_hx > 0 ? qss_hx - 1 : 0))
    while [ "$qss_r" -lt 7 ]; do
        od -An -v -tx1 -j $((13 + ((qss_y0 + qss_r) * 64 + qss_x0) * 3)) -N 21 "$1" 2>/dev/null
        qss_r=$((qss_r + 1))
    done
}
qss_sq() { timeout 2 grim -t ppm -g "$qss_cg" "$qss_dir/$1.ppm" 2>/dev/null; }
qss_cursor_hide() {
    qss_settle=$1
    case $(hyprctl getoption cursor:invisible -j 2>/dev/null) in *'"bool": false'*) ;; *) return 0 ;; esac
    qss_cg=; qss_moved=
    qss_cp=$(hyprctl cursorpos 2>/dev/null)
    set -- $(printf '%s' "$qss_cp" | tr -d ,)
    if [ $# -eq 2 ]; then
        qss_gx=$(($1 > 32 ? $1 - 32 : 0)); qss_gy=$(($2 > 32 ? $2 - 32 : 0))
        qss_hx=$(($1 - qss_gx)); qss_hy=$(($2 - qss_gy))
        [ "$qss_hx" -le 56 ] && [ "$qss_hy" -le 56 ] && qss_cg="$qss_gx,$qss_gy 64x64"
    fi
    [ -n "$qss_cg" ] && qss_sq cur0 || qss_cg=
    if [ -n "$qss_cg" ] && [ "$qss_settle" = settle ]; then
        qss_n=0
        while [ "$qss_n" -lt 8 ]; do
            qss_n=$((qss_n + 1))
            sleep 0.03
            qss_sq cur1 || break
            cmp -s "$qss_dir/cur0.ppm" "$qss_dir/cur1.ppm" && break
            mv -f "$qss_dir/cur1.ppm" "$qss_dir/cur0.ppm"
        done
        rm -f "$qss_dir/cur1.ppm"
    fi
    qss_cursor_mark=$(mktemp "${XDG_RUNTIME_DIR:-/tmp}/qsshot-cursor.XXXXXX") || qss_cursor_mark=
    qss_cursor_set true || { rm -f "$qss_cursor_mark"; return 0; }
    qss_ms; qss_t0=$qss_t
    qss_cursor_hid=1
    [ -z "$qss_cursor_mark" ] || setsid -f sh -c 'sleep 4; [ -e "$1" ] || exit 0; rm -f "$1"
        [ "$(hyprctl keyword cursor:invisible false 2>/dev/null)" = ok ] || hyprctl eval "hl.config({cursor={invisible=false}})"' \
        sh "$qss_cursor_mark" </dev/null >/dev/null 2>&1
    if [ -z "$qss_cg" ]; then sleep 1.1; return 0; fi
    qss_hot0=$(qss_hot "$qss_dir/cur0.ppm")
    # Rows of the square above any cursor shape: it reaches up at most half
    # its size from the hotspot (see scripts/stills.sh)
    qss_cs=${HYPRCURSOR_SIZE:-${XCURSOR_SIZE:-24}}
    case $qss_cs in ''|*[!0-9]*) qss_cs=24 ;; esac
    qss_top=$((qss_hy - qss_cs / 2 - 1))
    while :; do
        qss_ms; qss_el=$((qss_t - qss_t0))
        [ "$qss_el" -ge 1600 ] && break
        [ "$(hyprctl cursorpos 2>/dev/null)" = "$qss_cp" ] || qss_moved=1
        if [ -n "$qss_moved" ]; then
            [ "$qss_el" -ge 1100 ] && break
            sleep 0.05; continue
        fi
        qss_sq cur2 || { sleep 1.1; break; }
        # Moving content (a video) changes the hotspot's pixels with the
        # cursor still drawn, and two grabs can match (the same frame), which
        # looked like the cursor leaving. The square's rows above the cursor
        # ($qss_top) never hold it: a change there since before the switch
        # is moving content, which waits the fixed time like a moving mouse.
        # (Only the top 8 rows missed a clock now and then.)
        if [ "$qss_top" -ge 4 ] && ! cmp -s -n $((13 + qss_top * 192)) "$qss_dir/cur0.ppm" "$qss_dir/cur2.ppm"; then
            qss_moved=1; continue
        fi
        if [ "$(qss_hot "$qss_dir/cur2.ppm")" != "$qss_hot0" ]; then
            cmp -s "$qss_dir/cur1.ppm" "$qss_dir/cur2.ppm" && break
            [ "$qss_el" -ge 1100 ] && break
        fi
        mv -f "$qss_dir/cur2.ppm" "$qss_dir/cur1.ppm"
        sleep 0.01
    done
    rm -f "$qss_dir/cur0.ppm" "$qss_dir/cur1.ppm" "$qss_dir/cur2.ppm"
}
qss_cursor_show() {
    [ -n "$qss_cursor_hid" ] || return 0
    qss_cursor_hid=
    qss_cursor_set false
    rm -f "$qss_cursor_mark"
}
