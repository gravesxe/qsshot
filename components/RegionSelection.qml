/*
 * Copyright (c) 2026 Ronin-CK
 *
 * This source code is licensed under the MIT license found in the
 * LICENSE file in the root directory of this source tree.
 */

import QtQuick

// Region-selection state shared by every monitor's RegionSelector.
// All coordinates are GLOBAL compositor layout coordinates (logical pixels),
// so one drag can span several monitors; each RegionSelector renders its own
// slice by subtracting its monitor's offset.
QtObject {
    id: sel

    property bool selecting: false
    property bool canceled: false
    property real startX: 0
    property real startY: 0
    // Last known pointer position of the active drag.
    property real cursorX: 0
    // Pointer position in global layout coordinates, shared by every
    // monitor, so the crosshair guides line up across monitors.
    property real pointerX: 0
    property real pointerY: 0
    property real cursorY: 0
    // Raw rectangle under the pointer.
    property real targetX: 0
    property real targetY: 0
    property real targetWidth: 0
    property real targetHeight: 0
    // Animated rectangle that is actually drawn (follows target).
    property real selectionX: 0
    property real selectionY: 0
    property real selectionWidth: 0
    property real selectionHeight: 0
    property bool animateSelection: true
    // Aspect ratio lock (width:height, e.g. 16 and 9); 0 = free. Whole-number
    // ratios come in lowest terms, so the box grows in whole steps of
    // ratioW x ratioH and stays exact in pixels.
    property real ratioW: 0
    property real ratioH: 0
    readonly property bool ratioLocked: ratioW > 0 && ratioH > 0
    // How far the pointer moved, before the ratio trims the box: a drag
    // along one edge is still a drag, not a click
    property real dragWidth: 0
    property real dragHeight: 0
    // Set once the pointer moved 5 px from the press, until the next press:
    // a plain click keeps the crosshair and never starts the box
    property bool dragged: false
    property bool globalAnimations: true

    // Detection (shell.qml runs qss-detect on the stills): areas found on
    // the screen, smallest first, in global coordinates, each
    // {kind, x, y, w, h}. Empty = detection off.
    property var areas: []
    // Outline the area under the pointer (region mode, not editing)
    property bool hoverOn: false
    // Drag corners snap to area edges within snapReach px
    property bool snapOn: false
    readonly property int snapReach: 8
    // The outlined area (null: none) and how many steps out from the
    // smallest one under the pointer the wheel went; it stays until the
    // pointer leaves it
    property var hover: null
    property int level: 0
    // The area outlined when the button went down: a click takes it
    property var pressHover: null
    // The outline, animated like the selection
    property real hoverX: 0
    property real hoverY: 0
    property real hoverWidth: 0
    property real hoverHeight: 0
    property bool animateHover: true
    readonly property bool hoverShown: hoverOn && hover !== null && !(selecting && dragged)

    function areasAt(x, y) {
        return sel.areas.filter((a) => x >= a.x && x < a.x + a.w && y >= a.y && y < a.y + a.h);
    }

    function setHover(a) {
        if (a && !sel.hover) {
            // From nothing: jump there, no slide from the last spot
            sel.animateHover = false;
            sel.hoverX = a.x;
            sel.hoverY = a.y;
            sel.hoverWidth = a.w;
            sel.hoverHeight = a.h;
            sel.animateHover = true;
        } else if (a) {
            sel.hoverX = a.x;
            sel.hoverY = a.y;
            sel.hoverWidth = a.w;
            sel.hoverHeight = a.h;
        }
        sel.hover = a;
    }

    function refreshHover() {
        // While the button is down the outline holds still (a click takes
        // it); a real drag hides it
        if (!sel.hoverOn || (sel.selecting && sel.dragged)) {
            sel.level = 0;
            sel.setHover(null);
            return;
        }
        if (sel.selecting)
            return;
        const s = sel.areasAt(sel.pointerX, sel.pointerY);
        const kept = sel.level > 0 && sel.hover ? s.indexOf(sel.hover) : -1;
        sel.level = kept >= 0 ? kept : 0;
        sel.setHover(s.length ? s[sel.level] : null);
    }

    // Wheel: +1 = out to the next bigger area round the pointer, -1 = in
    function stepHover(d) {
        const s = sel.areasAt(sel.pointerX, sel.pointerY);
        if (!sel.hoverOn || sel.selecting || !s.length)
            return;
        const i = sel.hover ? s.indexOf(sel.hover) : -1;
        sel.level = Math.max(0, Math.min(s.length - 1, (i < 0 ? 0 : i) + d));
        sel.setHover(s[sel.level]);
    }

    onPointerXChanged: refreshHover()
    onPointerYChanged: refreshHover()
    onHoverOnChanged: refreshHover()
    onAreasChanged: {
        sel.hover = null;
        sel.refreshHover();
    }
    onDraggedChanged: refreshHover()

    // The nearest area edge within snapReach of v: x edges (xs) or y
    // edges, only those that run past the pointer (o: its other coordinate)
    function snapEdge(v, xs, o) {
        let best = v, bd = sel.snapReach + 0.5;
        const r = sel.snapReach;
        for (const a of sel.areas) {
            if (xs ? o < a.y - r || o > a.y + a.h + r : o < a.x - r || o > a.x + a.w + r)
                continue;
            for (const e of xs ? [a.x, a.x + a.w] : [a.y, a.y + a.h]) {
                const d = Math.abs(e - v);
                if (d < bd) {
                    bd = d;
                    best = e;
                }
            }
        }
        return best;
    }

    function snapping(free) {
        return sel.snapOn && !free && !sel.ratioLocked && sel.areas.length > 0;
    }

    // The box starts as a point at the press, so it grows from the cursor.
    // free: no snapping to edges (Ctrl held)
    function begin(x, y, free) {
        sel.pressHover = sel.hoverShown ? sel.hover : null;
        if (sel.snapping(free)) {
            const sx = sel.snapEdge(x, true, y);
            y = sel.snapEdge(y, false, x);
            x = sx;
        }
        sel.animateSelection = false;
        sel.selectionX = x;
        sel.selectionY = y;
        sel.selectionWidth = 0;
        sel.selectionHeight = 0;
        sel.animateSelection = true;
        sel.canceled = false;
        sel.selecting = true;
        sel.startX = x;
        sel.startY = y;
        sel.cursorX = x;
        sel.cursorY = y;
        sel.targetX = x;
        sel.targetY = y;
        sel.targetWidth = 0;
        sel.targetHeight = 0;
        sel.dragWidth = 0;
        sel.dragHeight = 0;
        sel.dragged = false;
    }

    // Biggest box of the locked ratio inside w x h: [width, height]
    function fit(w, h) {
        if (!sel.ratioLocked)
            return [w, h];

        let k = Math.min(w / sel.ratioW, h / sel.ratioH);
        if (Number.isInteger(sel.ratioW) && Number.isInteger(sel.ratioH))
            k = Math.floor(k);

        return [k * sel.ratioW, k * sel.ratioH];
    }

    function update(x, y, free) {
        sel.cursorX = x;
        sel.cursorY = y;
        sel.dragWidth = Math.abs(x - sel.startX);
        sel.dragHeight = Math.abs(y - sel.startY);
        if (sel.dragWidth >= 5 || sel.dragHeight >= 5)
            sel.dragged = true;
        // The corner under the pointer snaps to an edge near it
        if (sel.snapping(free)) {
            const sx = sel.snapEdge(x, true, y);
            y = sel.snapEdge(y, false, x);
            x = sx;
        }
        // With a ratio, the box is the biggest one that fits inside the
        // dragged rectangle, anchored at the press point
        const f = sel.fit(Math.abs(x - sel.startX), Math.abs(y - sel.startY));
        sel.targetWidth = f[0];
        sel.targetHeight = f[1];
        sel.targetX = x < sel.startX ? sel.startX - f[0] : sel.startX;
        sel.targetY = y < sel.startY ? sel.startY - f[1] : sel.startY;
    }

    // Show a finished box at once (the built-in editor's area)
    function show(x, y, w, h) {
        sel.animateSelection = false;
        sel.targetX = x;
        sel.targetY = y;
        sel.targetWidth = w;
        sel.targetHeight = h;
        sel.selectionX = x;
        sel.selectionY = y;
        sel.selectionWidth = w;
        sel.selectionHeight = h;
        sel.selecting = false;
        sel.dragged = false;
        sel.canceled = false;
        sel.animateSelection = true;
    }

    function clear(originX, originY) {
        sel.animateSelection = false;
        sel.targetX = originX;
        sel.targetY = originY;
        sel.targetWidth = 0;
        sel.targetHeight = 0;
        sel.selectionX = originX;
        sel.selectionY = originY;
        sel.selectionWidth = 0;
        sel.selectionHeight = 0;
        sel.selecting = false;
        sel.dragged = false;
        sel.animateSelection = true;
    }

    property Timer updateTimer: Timer {
        interval: 16
        repeat: true
        running: sel.selecting && sel.dragged && !sel.canceled
        onTriggered: {
            sel.selectionX = sel.targetX;
            sel.selectionY = sel.targetY;
            sel.selectionWidth = sel.targetWidth;
            sel.selectionHeight = sel.targetHeight;
        }
    }

    Behavior on selectionX {
        enabled: sel.animateSelection && sel.globalAnimations

        SpringAnimation {
            spring: 5
            damping: 0.7
            mass: 1.0
            epsilon: 0.1
        }

    }

    Behavior on selectionY {
        enabled: sel.animateSelection && sel.globalAnimations

        SpringAnimation {
            spring: 5
            damping: 0.7
            mass: 1.0
            epsilon: 0.1
        }

    }

    Behavior on selectionWidth {
        enabled: sel.animateSelection && sel.globalAnimations

        SpringAnimation {
            spring: 5
            damping: 0.7
            mass: 1.0
            epsilon: 0.1
        }

    }

    Behavior on hoverX {
        enabled: sel.animateHover && sel.globalAnimations

        SpringAnimation {
            spring: 5
            damping: 0.7
            mass: 1.0
            epsilon: 0.1
        }

    }

    Behavior on hoverY {
        enabled: sel.animateHover && sel.globalAnimations

        SpringAnimation {
            spring: 5
            damping: 0.7
            mass: 1.0
            epsilon: 0.1
        }

    }

    Behavior on hoverWidth {
        enabled: sel.animateHover && sel.globalAnimations

        SpringAnimation {
            spring: 5
            damping: 0.7
            mass: 1.0
            epsilon: 0.1
        }

    }

    Behavior on hoverHeight {
        enabled: sel.animateHover && sel.globalAnimations

        SpringAnimation {
            spring: 5
            damping: 0.7
            mass: 1.0
            epsilon: 0.1
        }

    }

    Behavior on selectionHeight {
        enabled: sel.animateSelection && sel.globalAnimations

        SpringAnimation {
            spring: 5
            damping: 0.7
            mass: 1.0
            epsilon: 0.1
        }

    }

}
