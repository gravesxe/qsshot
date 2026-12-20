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

    // The box starts as a point at the press, so it grows from the cursor.
    function begin(x, y) {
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

    function update(x, y) {
        sel.cursorX = x;
        sel.cursorY = y;
        sel.dragWidth = Math.abs(x - sel.startX);
        sel.dragHeight = Math.abs(y - sel.startY);
        if (sel.dragWidth >= 5 || sel.dragHeight >= 5)
            sel.dragged = true;
        // With a ratio, the box is the biggest one that fits inside the
        // dragged rectangle, anchored at the press point
        const f = sel.fit(sel.dragWidth, sel.dragHeight);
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
