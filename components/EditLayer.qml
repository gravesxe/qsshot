/*
 * Copyright (c) 2026 gravesxe
 *
 * This source code is licensed under the MIT license found in the
 * LICENSE file in the root directory of this source tree.
 */

// Built-in editor, one per monitor: draws the shapes on the picked area and
// turns drags inside it into new shapes. The list of shapes, undo/redo and
// the area live in shell.qml (shared by every monitor, so an area across
// two monitors shows on both). After capture, hqf-edit (scripts/edit.rs)
// draws the same shapes into the image: keep arrowGeometry in step with
// arrow_geometry there.
//
// A press outside the area is passed down to the RegionSelector beneath,
// which starts a new area; a right click drops the area. The Select tool
// moves a shape (drag it) or resizes it (drag a handle), like satty's
// pointer: a shape is hit within 7 px of its line.

import QtQuick
import QtQuick.Shapes

Item {
    id: editor

    // {x, y, w, h} in global layout coordinates, or null
    property var area: null
    // Shapes in area coordinates (see shell.qml editOps), and the one being drawn
    property var ops: []
    property var current: null
    property string tool: "arrow"
    property bool canUndo: false
    property bool canRedo: false
    property color strokeColor: "#ff3b30"
    property real strokeWidth: 4
    // This monitor's top-left corner in global layout coordinates
    property real offsetX: 0
    property real offsetY: 0
    property var theme: null
    // Shape picked with the Select tool (index in ops), -1 = none
    property int selected: -1
    // Space at the bottom of the monitor the toolbar must leave free (the bar)
    property real bottomReserve: 0
    readonly property var selectedOp: selected >= 0 && selected < ops.length ? ops[selected] : null

    signal picked(int index)
    // A move or resize is about to change shape `index` (for undo)
    signal changeStarted()
    signal opChanged(int index, var op)
    signal drawing(var op)
    signal drawn(var op)
    signal leave(bool keepBox)
    signal toolPicked(string tool)
    signal undo()
    signal redo()
    signal done()

    // The area in this monitor's coordinates
    readonly property real ax: area ? area.x - offsetX : 0
    readonly property real ay: area ? area.y - offsetY : 0
    readonly property real aw: area ? area.w : 0
    readonly property real ah: area ? area.h : 0
    // The toolbar shows on the monitor holding the area's centre
    readonly property bool hasBar: area !== null && ax + aw / 2 >= 0 && ax + aw / 2 < width && ay + ah / 2 >= 0 && ay + ah / 2 < height

    // "#rrggbbaa" for hqf-edit (QML would read 8 digits as #aarrggbb)
    function hex(c) {
        return "#" + [c.r, c.g, c.b, c.a].map((v) => Math.round(v * 255).toString(16).padStart(2, "0")).join("");
    }

    function makeOp(x1, y1, x2, y2) {
        const c = hex(editor.strokeColor), s = editor.strokeWidth;
        if (editor.tool === "rect")
            return { t: "rect", x: x1, y: y1, w: x2 - x1, h: y2 - y1, c: c, s: s };
        return { t: "arrow", x1: x1, y1: y1, x2: x2, y2: y2, c: c, s: s };
    }

    function distToSegment(px, py, x1, y1, x2, y2) {
        const dx = x2 - x1, dy = y2 - y1;
        const l2 = dx * dx + dy * dy;
        const t = l2 > 0 ? Math.max(0, Math.min(1, ((px - x1) * dx + (py - y1) * dy) / l2)) : 0;
        return Math.hypot(px - x1 - t * dx, py - y1 - t * dy);
    }

    // A box's edges, whatever way it was dragged
    function bounds(op) {
        return { l: Math.min(op.x, op.x + op.w), t: Math.min(op.y, op.y + op.h), r: Math.max(op.x, op.x + op.w), b: Math.max(op.y, op.y + op.h) };
    }

    // Topmost shape whose line is within 7 px of (x, y), -1 if none.
    // A box is picked by its outline, so shapes inside it stay reachable.
    function hitShape(x, y) {
        for (let i = editor.ops.length - 1; i >= 0; i--) {
            const op = editor.ops[i];
            const tol = 7 + op.s / 2;
            if (op.t === "arrow") {
                if (distToSegment(x, y, op.x1, op.y1, op.x2, op.y2) <= tol)
                    return i;
            } else {
                const b = bounds(op);
                const inOuter = x >= b.l - tol && x <= b.r + tol && y >= b.t - tol && y <= b.b + tol;
                const inInner = x > b.l + tol && x < b.r - tol && y > b.t + tol && y < b.b - tol;
                if (inOuter && !inInner)
                    return i;
            }
        }
        return -1;
    }

    // Resize handles: an arrow's two ends, a box's corners and edge middles
    function handles(op) {
        if (!op)
            return [];
        if (op.t === "arrow")
            return [{ id: "p1", x: op.x1, y: op.y1 }, { id: "p2", x: op.x2, y: op.y2 }];
        const b = bounds(op), mx = (b.l + b.r) / 2, my = (b.t + b.b) / 2;
        return [{ id: "tl", x: b.l, y: b.t }, { id: "t", x: mx, y: b.t }, { id: "tr", x: b.r, y: b.t }, { id: "l", x: b.l, y: my }, { id: "r", x: b.r, y: my }, { id: "bl", x: b.l, y: b.b }, { id: "b", x: mx, y: b.b }, { id: "br", x: b.r, y: b.b }];
    }

    function hitHandle(op, x, y) {
        const hs = handles(op);
        for (let i = 0; i < hs.length; i++) {
            if (Math.abs(x - hs[i].x) <= 8 && Math.abs(y - hs[i].y) <= 8)
                return hs[i].id;
        }
        return "";
    }

    function moved(op, dx, dy) {
        const o = Object.assign({}, op);
        if (o.t === "arrow") {
            o.x1 += dx;
            o.y1 += dy;
            o.x2 += dx;
            o.y2 += dy;
        } else {
            o.x += dx;
            o.y += dy;
        }
        return o;
    }

    // op with handle h dragged by (dx, dy). A box's edges may cross over.
    function resized(op, h, dx, dy) {
        const o = Object.assign({}, op);
        if (o.t === "arrow") {
            if (h === "p1") {
                o.x1 += dx;
                o.y1 += dy;
            } else {
                o.x2 += dx;
                o.y2 += dy;
            }
            return o;
        }
        const b = bounds(op);
        if (h.includes("l"))
            b.l += dx;
        if (h.includes("r"))
            b.r += dx;
        if (h.includes("t"))
            b.t += dy;
        if (h.includes("b"))
            b.b += dy;
        o.x = Math.min(b.l, b.r);
        o.y = Math.min(b.t, b.b);
        o.w = Math.abs(b.r - b.l);
        o.h = Math.abs(b.b - b.t);
        return o;
    }

    function handleCursor(h) {
        if (h === "tl" || h === "br")
            return Qt.SizeFDiagCursor;
        if (h === "tr" || h === "bl")
            return Qt.SizeBDiagCursor;
        if (h === "t" || h === "b")
            return Qt.SizeVerCursor;
        if (h === "l" || h === "r")
            return Qt.SizeHorCursor;
        return Qt.SizeAllCursor;
    }

    // Too small to mean anything (a click): not kept
    function tooSmall(op) {
        if (op.t === "rect")
            return Math.abs(op.w) < 3 || Math.abs(op.h) < 3;
        return Math.hypot(op.x2 - op.x1, op.y2 - op.y1) < 5;
    }

    component Annotation: Shape {
        id: shape

        property var op: null
        function qcolor(h) {
            const n = (i) => parseInt(h.substr(i, 2), 16) / 255;
            return Qt.rgba(n(1), n(3), n(5), h.length > 7 ? n(7) : 1);
        }

        // Same as arrow_geometry in scripts/edit.rs: the head is 4 x width + 8
        // long, at most 60 % of the arrow, as wide as long; the shaft stops
        // inside it. null for an arrow under 1 px.
        function arrowGeometry(x1, y1, x2, y2, w) {
            const dx = x2 - x1, dy = y2 - y1;
            const len = Math.hypot(dx, dy);
            if (len < 1)
                return null;
            const ux = dx / len, uy = dy / len;
            const head = Math.min(w * 4 + 8, len * 0.6);
            const half = head * 0.5;
            const bx = x2 - ux * head, by = y2 - uy * head;
            const nx = -uy, ny = ux;
            return {
                shaft: [Qt.point(x1, y1), Qt.point(x2 - ux * head * 0.7, y2 - uy * head * 0.7)],
                head: [Qt.point(x2, y2), Qt.point(bx + nx * half, by + ny * half), Qt.point(bx - nx * half, by - ny * half), Qt.point(x2, y2)]
            };
        }

        readonly property bool isArrow: op !== null && op.t === "arrow"
        readonly property bool isRect: op !== null && op.t === "rect"
        readonly property var geo: isArrow ? shape.arrowGeometry(op.x1, op.y1, op.x2, op.y2, op.s) : null
        readonly property color col: op ? shape.qcolor(op.c) : "transparent"

        anchors.fill: parent
        preferredRendererType: Shape.CurveRenderer

        // Arrow shaft
        ShapePath {
            strokeColor: shape.geo ? shape.col : "transparent"
            strokeWidth: shape.op ? shape.op.s : 0
            fillColor: "transparent"
            capStyle: ShapePath.RoundCap

            PathPolyline {
                path: shape.geo ? shape.geo.shaft : []
            }

        }

        // Arrow head
        ShapePath {
            strokeColor: "transparent"
            strokeWidth: 0
            fillColor: shape.geo ? shape.col : "transparent"

            PathPolyline {
                path: shape.geo ? shape.geo.head : []
            }

        }

        // Box (any drag direction)
        ShapePath {
            strokeColor: shape.isRect ? shape.col : "transparent"
            strokeWidth: shape.op ? shape.op.s : 0
            fillColor: "transparent"
            joinStyle: ShapePath.MiterJoin

            PathRectangle {
                x: shape.isRect ? Math.min(shape.op.x, shape.op.x + shape.op.w) : 0
                y: shape.isRect ? Math.min(shape.op.y, shape.op.y + shape.op.h) : 0
                width: shape.isRect ? Math.abs(shape.op.w) : 0
                height: shape.isRect ? Math.abs(shape.op.h) : 0
            }

        }

    }

    // The shapes, cut to the area (hqf-edit cuts them at the image's edge)
    Item {
        x: editor.ax
        y: editor.ay
        width: editor.aw
        height: editor.ah
        clip: true

        Repeater {
            model: editor.ops

            delegate: Annotation {
                required property var modelData

                op: modelData
            }

        }

        Annotation {
            op: editor.current
            visible: editor.current !== null
        }

    }

    // The picked shape: its box (dashed) and handles. Not cut to the area,
    // so handles on its edge stay whole.
    Item {
        x: editor.ax
        y: editor.ay
        visible: editor.selectedOp !== null && editor.tool === "select"

        Shape {
            id: selBox

            readonly property var b: editor.selectedOp && editor.selectedOp.t === "rect" ? editor.bounds(editor.selectedOp) : null
            visible: b !== null
            preferredRendererType: Shape.CurveRenderer

            ShapePath {
                strokeColor: editor.theme ? editor.theme.accent : "white"
                strokeWidth: 1
                strokeStyle: ShapePath.DashLine
                dashPattern: [4, 4]
                fillColor: "transparent"

                PathRectangle {
                    readonly property real pad: editor.selectedOp ? editor.selectedOp.s / 2 + 3 : 0
                    x: selBox.b ? selBox.b.l - pad : 0
                    y: selBox.b ? selBox.b.t - pad : 0
                    width: selBox.b ? selBox.b.r - selBox.b.l + 2 * pad : 0
                    height: selBox.b ? selBox.b.b - selBox.b.t + 2 * pad : 0
                }

            }

        }

        Repeater {
            model: editor.handles(editor.selectedOp)

            delegate: Rectangle {
                required property var modelData

                x: modelData.x - width / 2
                y: modelData.y - height / 2
                width: 10
                height: 10
                radius: 2
                color: "white"
                border.color: editor.theme ? editor.theme.accent : "black"
                border.width: 2
            }

        }

    }

    MouseArea {
        id: input

        // "": nothing, "draw": a new shape, "move" / "resize": the Select
        // tool on shape `index` (from `orig`, handle `handle`)
        property string action: ""
        property real sx: 0
        property real sy: 0
        property int index: -1
        property var orig: null
        property string handle: ""
        property bool changed: false

        function inside(x, y) {
            return x >= editor.ax && x < editor.ax + editor.aw && y >= editor.ay && y < editor.ay + editor.ah;
        }

        anchors.fill: parent
        hoverEnabled: true
        acceptedButtons: Qt.LeftButton | Qt.RightButton
        cursorShape: {
            const ins = inside(mouseX, mouseY);
            if (editor.tool !== "select")
                return ins ? Qt.CrossCursor : Qt.ArrowCursor;
            if (action === "move")
                return Qt.ClosedHandCursor;
            if (action === "resize")
                return editor.handleCursor(handle);
            const lx = mouseX - editor.ax, ly = mouseY - editor.ay;
            const h = editor.hitHandle(editor.selectedOp, lx, ly);
            if (h)
                return editor.handleCursor(h);
            return ins && editor.hitShape(lx, ly) >= 0 ? Qt.OpenHandCursor : Qt.ArrowCursor;
        }
        onPressed: (mouse) => {
            if (!editor.area)
                return ;
            if (mouse.button === Qt.RightButton) {
                editor.leave(false);
                return ;
            }
            const lx = mouse.x - editor.ax, ly = mouse.y - editor.ay;
            sx = lx;
            sy = ly;
            changed = false;
            if (editor.tool === "select") {
                // The picked shape's handles first (they may stick out of the area)
                const h = editor.hitHandle(editor.selectedOp, lx, ly);
                if (h) {
                    action = "resize";
                    handle = h;
                    index = editor.selected;
                    orig = editor.selectedOp;
                    return ;
                }
                if (inside(mouse.x, mouse.y)) {
                    const i = editor.hitShape(lx, ly);
                    editor.picked(i);
                    if (i >= 0) {
                        action = "move";
                        index = i;
                        orig = editor.ops[i];
                    }
                    return ;
                }
            }
            if (!inside(mouse.x, mouse.y)) {
                // A new area: the RegionSelector beneath takes this press
                editor.leave(true);
                mouse.accepted = false;
                return ;
            }
            action = "draw";
            editor.drawing(editor.makeOp(sx, sy, sx, sy));
        }
        onPositionChanged: (mouse) => {
            const lx = mouse.x - editor.ax, ly = mouse.y - editor.ay;
            if (action === "draw") {
                editor.drawing(editor.makeOp(sx, sy, lx, ly));
            } else if (action === "move" || action === "resize") {
                const dx = lx - sx, dy = ly - sy;
                if (!changed && (dx !== 0 || dy !== 0)) {
                    // One undo step per drag, and none for a plain click
                    changed = true;
                    editor.changeStarted();
                }
                if (changed)
                    editor.opChanged(index, action === "move" ? editor.moved(orig, dx, dy) : editor.resized(orig, handle, dx, dy));
            }
        }
        onReleased: (mouse) => {
            const was = action;
            action = "";
            if (was !== "draw")
                return ;
            const op = editor.makeOp(sx, sy, mouse.x - editor.ax, mouse.y - editor.ay);
            if (editor.tooSmall(op))
                editor.drawing(null);
            else
                editor.drawn(op);
        }
        onCanceled: {
            if (action === "draw")
                editor.drawing(null);
            action = "";
        }
    }

    // Toolbar: under the area, else above it, else inside its bottom edge
    Rectangle {
        id: bar

        readonly property real gap: 12

        visible: editor.hasBar
        width: tools.implicitWidth + 12
        height: 40
        radius: height / 2
        color: editor.theme ? editor.theme.barBackground : Qt.rgba(0.05, 0.07, 0.09, 0.75)
        border.color: editor.theme ? editor.theme.barBorder : "transparent"
        border.width: 1
        x: Math.max(10, Math.min(editor.width - width - 10, editor.ax + editor.aw / 2 - width / 2))
        y: {
            const below = editor.ay + editor.ah + gap;
            if (below + height <= editor.height - editor.bottomReserve - 10)
                return below;
            const above = editor.ay - gap - height;
            if (above >= 10)
                return above;
            return Math.max(10, Math.min(editor.height - editor.bottomReserve - height - 10, editor.ay + editor.ah - height - gap));
        }

        Row {
            id: tools

            anchors.centerIn: parent
            spacing: 2

            ToolButton {
                theme: editor.theme
                label: "Select"
                key: "V"
                tip: "Drag a shape to move it, or its handles to resize it. Delete removes it."
                selected: editor.tool === "select"
                onClicked: editor.toolPicked("select")
            }

            ToolButton {
                theme: editor.theme
                label: "Arrow"
                key: "A"
                tip: "Drag inside the area to draw an arrow."
                selected: editor.tool === "arrow"
                onClicked: editor.toolPicked("arrow")
            }

            ToolButton {
                theme: editor.theme
                label: "Box"
                key: "R"
                tip: "Drag inside the area to draw a box."
                selected: editor.tool === "rect"
                onClicked: editor.toolPicked("rect")
            }

            ToolButton {
                theme: editor.theme
                label: "Undo"
                key: "Ctrl+Z"
                tip: "Remove the last shape."
                enabled: editor.canUndo
                onClicked: editor.undo()
            }

            ToolButton {
                theme: editor.theme
                label: "Redo"
                key: "Ctrl+Shift+Z"
                tip: "Bring back the last removed shape."
                enabled: editor.canRedo
                onClicked: editor.redo()
            }

            ToolButton {
                theme: editor.theme
                label: "Done"
                key: "Enter"
                tip: "Capture the area with the shapes. Drag outside it to pick a new area, Escape to drop it."
                accent: true
                onClicked: editor.done()
            }

        }

    }

    component ToolButton: Rectangle {
        id: btn

        property string label: ""
        property string key: ""
        property string tip: ""
        property bool selected: false
        property bool accent: false
        // Inline components can't see the outer ids
        property var theme: null

        signal clicked()

        width: text.implicitWidth + 28
        height: 32
        anchors.verticalCenter: parent ? parent.verticalCenter : undefined
        radius: height / 2
        opacity: enabled ? 1 : 0.4
        color: {
            if (!btn.theme)
                return "transparent";
            if (selected || accent)
                return btn.theme.accent;
            return ma.containsMouse ? Qt.rgba(1, 1, 1, 0.08) : "transparent";
        }

        Text {
            id: text

            anchors.centerIn: parent
            text: btn.label
            color: btn.theme ? ((btn.selected || btn.accent) ? btn.theme.accentText : btn.theme.barText) : "white"
            font.pixelSize: 13
            // One weight for all: picking a tool never shifts the bar
            font.weight: Font.DemiBold
        }

        MouseArea {
            id: ma

            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: {
                tipItem.dismiss();
                btn.clicked();
            }
        }

        HoverTip {
            id: tipItem

            theme: btn.theme
            title: btn.label
            key: btn.key
            description: btn.tip
            hovering: ma.containsMouse
        }

    }

}
