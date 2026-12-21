/*
 * Copyright (c) 2026 gravesxe
 *
 * This source code is licensed under the MIT license found in the
 * LICENSE file in the root directory of this source tree.
 */

// Built-in editor, one per monitor: draws the shapes on the picked area and
// turns drags inside it into new shapes. The list of shapes, undo/redo and
// the area live in shell.qml (shared by every monitor, so an area across
// two monitors shows on both). After capture, qss-edit (scripts/edit.rs)
// draws the same shapes into the image: keep arrowGeometry in step with
// arrow_geometry there.
//
// A press outside the area is passed down to the RegionSelector beneath,
// which starts a new area; a right click drops the area. The Select tool
// moves a shape (drag it) or resizes it (drag a handle), like satty's
// pointer: a shape is hit within 7 px of its line.
//
// Under the toolbar, smaller pills set how the current tool draws (colour,
// rounded corners, open arrow head, filled or blurred box); with Select
// they change the picked shape. Colour opens ColourPanel.

import QtQuick
import QtQuick.Effects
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
    // How new shapes look (shell.qml editStyle): colour "#rrggbbaa",
    // arrowRound, arrowOpen, lineRound, boxRound, boxStyle (outline, fill, blur)
    property var style: ({ "colour": "#ff3b30ff", "arrowRound": false, "arrowOpen": false, "lineRound": false, "brushRound": false, "boxRound": false, "boxStyle": "outline" })
    // Line width of a new shape of type t (style arrowSize, lineSize,
    // boxSize, circleSize, brushSize)
    function strokeFor(t) {
        return Number(style[strokeKeys[t]]) || 4;
    }
    readonly property var strokeKeys: ({ "arrow": "arrowSize", "line": "lineSize", "rect": "boxSize", "ellipse": "circleSize", "brush": "brushSize" })
    // A rounded box's corner radius, and the blur strength, in pixels
    property real radius: 10
    property real blurStrength: 8
    // Colours offered in the colour panel
    property var swatches: []
    property bool colourOpen: false
    property bool sizeOpen: false
    // Pixel eraser: tip size in px (style eraserMode/eraserShape pick the rest)
    property real eraserSize: 20
    // The frozen screen of this monitor, which blur boxes blur (null: not
    // frozen, they show as a plain frosted box)
    property Item backdrop: null
    // This monitor's top-left corner in global layout coordinates
    property real offsetX: 0
    property real offsetY: 0
    property var theme: null
    // Shape picked with the Select tool (index in ops), -1 = none
    property int selected: -1
    // Space at the bottom of the monitor the toolbar must leave free (the bar)
    property real bottomReserve: 0
    property real topReserve: 0
    property real leftReserve: 0
    property real rightReserve: 0
    // Space above the area taken by the size label (RegionSelector), which
    // the toolbar must not cover when it goes above the area
    property real labelSpace: 0
    // Text being typed (shell.qml editTyping) or null, and the text settings
    property var typing: null
    property real textSize: 20
    property string textFont: "Atkinson Hyperlegible Next"
    // Numbered marker: circle diameter in px ([edit] markerSize)
    property real markerSize: 28
    // Highlighter: a band this tall in Line mode, and the colour's opacity
    property real highlightHeight: 22
    property real highlightOpacity: 0.4
    // Shift is held during the drag: a circle stays round
    property bool shiftHeld: false
    // [region] minSize: how far a drag outside the area must go (both ways)
    // before it picks a new area; and true while it does (the shapes and
    // toolbar step aside, the new box shows)
    property real minSize: 20
    property bool reselecting: false
    // Several picked shapes (Select), and the selection box being dragged
    // (area coordinates, null when none)
    property var group: []
    property var band: null
    // A drag outside the area can pick a new one (region mode, not window)
    property bool canReselect: true
    // Brush: smoothing passes (0 = off), and holding still at the end of a
    // nearly straight stroke turns it into a straight line
    property int smoothPasses: 2
    property bool straighten: true
    // The next marker's number: one more than the highest one there
    // Pixel eraser strokes drawn after shape i: they rub out its pixels.
    // Only the finished ones: the stroke being drawn is one shared mask
    // (liveEraseMask), so a move never rebuilds every shape's mask.
    // Only strokes whose box reaches the shape's: the rest can't touch it.
    function erasersAfter(i) {
        const out = [];
        const e = i >= 0 && i < ops.length ? extent(ops[i]) : null;
        for (let k = i + 1; e && k < ops.length; k++) {
            if (ops[k].t !== "erase")
                continue;
            // An arrow's head reaches past its line (up to 4 x width + 8)
            const b = bounds(ops[k]), h = ops[k].s / 2 + 2 + (ops[i].t === "arrow" ? 4 * (ops[i].s || 0) + 8 : 0);
            if (b.r + h >= e.l && b.l - h <= e.r && b.b + h >= e.t && b.t - h <= e.b)
                out.push(ops[k]);
        }
        return out;
    }

    // Slots for the shapes (see the shapes Repeater): one per shape
    ListModel {
        id: slotModel
    }

    function syncSlots() {
        while (slotModel.count < ops.length)
            slotModel.append({});
        if (slotModel.count > ops.length)
            slotModel.remove(ops.length, slotModel.count - ops.length);
    }

    onOpsChanged: syncSlots()
    Component.onCompleted: syncSlots()

    // Alt + drag of the area: how far the shapes are drawn from their own
    // spot until it ends (they then shift for real, once)
    property real shiftX: 0
    property real shiftY: 0
    // A Select move ({ids, dx, dy} or null): the moving shapes are only
    // drawn shifted until the drag ends (writing every move into ops made
    // slots update on both monitors)
    property var dragShift: null
    readonly property real dragX: dragShift ? dragShift.dx : 0
    readonly property real dragY: dragShift ? dragShift.dy : 0
    // The area touches this monitor: shapes are drawn here at all
    readonly property bool areaHere: ax < width && ax + aw > 0 && ay < height && ay + ah > 0

    readonly property bool liveErasing: current !== null && current.t === "erase"

    function eraseOp(pts) {
        return { t: "erase", p: pts.slice(), s: editor.eraserSize, shape: editor.style.eraserShape === "box" ? "box" : "circle" };
    }

    readonly property int nextMarker: ops.reduce((n, op) => op.t === "marker" ? Math.max(n, op.n) : n, 0) + 1
    // The typed text as an op, measured like the preview draws it
    readonly property var typingOp: typing ? textOp(typing, measurer.contentWidth, measurer.contentHeight, measurer.baselineOffset, Math.max(1, measurer.lineCount)) : null
    onTypingOpChanged: {
        if (typingOp && typingHere)
            typedOp(typingOp);
    }
    // This monitor shows the text field (it holds the text's top-left)
    readonly property bool typingHere: typing !== null && area !== null && ax + typing.x >= 0 && ax + typing.x < width && ay + typing.y >= 0 && ay + typing.y < height
    // The text being typed keeps its own size; a new one gets textSize
    readonly property real typeSize: typing && typing.size ? typing.size : textSize
    readonly property real textPadX: Math.round(typeSize * 0.5)
    readonly property real textPadY: Math.round(typeSize * 0.25)
    readonly property var selectedOp: selected >= 0 && selected < ops.length ? ops[selected] : null

    signal picked(int index)
    // A move or resize is about to change shape `index` (for undo)
    signal changeStarted()
    signal opChanged(int index, var op)
    // A Select move in progress (ids, dx, dy), or ended (null)
    signal moveShown(var shift)
    // Eraser: shape `index` is gone (changeStarted came first, once a sweep)
    signal erased(int index)
    // Alt + drag inside the area: move it ("begin", "move", "end",
    // "cancel"; global pointer position)
    signal areaMoved(string phase, real gx, real gy)
    signal drawing(var op)
    signal drawn(var op)
    signal leave(bool keepBox)
    // Select: shapes caught by a selection box, or Shift/Ctrl+click on shape i
    signal groupPicked(var indices)
    signal shapeToggled(int index)
    // A drag outside the area (global x, y): "begin" once it is past
    // minSize both ways, then "move", "end" (or "cancel"); shell.qml turns it
    // into a new area. A plain click outside does nothing.
    signal reselect(string phase, real x, real y)
    signal toolPicked(string tool)
    // A style pill or the colour panel changed `key` (see shell.qml setEditStyle)
    signal styleEdited(string key, var value, bool newStep)
    signal colourToggled(bool open)
    signal sizeToggled(bool open)
    // Text tool: type at (x, y) (box top-left), or text `index` again (-1 = new)
    signal typeAt(int index, real x, real y)
    signal typedText(string text)
    signal typedOp(var op)
    signal typingDone()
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

    // Which shape the option pills are for: the tool's, or with Select the
    // picked shape's ("" = none)
    readonly property string optsType: typing ? "text" : tool === "select" ? (group.length > 0 ? "group" : selectedOp ? selectedOp.t : "") : (["arrow", "line", "rect", "brush", "text", "marker", "highlight", "ellipse", "eraser"].indexOf(tool) !== -1 ? tool : "")
    // The options the pills show: the picked shape's, else the tool's
    readonly property var shownStyle: {
        if (typing)
            return Object.assign({}, style, { "colour": typing.c, "textFill": typing.bc !== "", "textSize": typeSize });
        // A group shows its first shape's colour
        const op = tool === "select" ? (group.length > 0 ? ops[group[0]] || null : selectedOp) : null;
        if (!op)
            return style;
        return { "colour": op.c, "arrowRound": !!op.r, "arrowOpen": !!op.o, "lineRound": !!op.r, "brushRound": !!op.r, "boxRound": (op.r || 0) > 0, "boxStyle": op.f || "outline", "textFill": !!op.bc, "circleFill": op.f === "fill", "arrowSize": op.s, "lineSize": op.s, "boxSize": op.s, "circleSize": op.s, "brushSize": op.s, "blurSize": op.b, "textSize": op.size, "markerSize": op.d };
    }
    // What the Size pill sets for the shown shape: "stroke" (line width),
    // "blur" (blur strength), "text" (font size), "marker" (diameter),
    // "highlight" (Line band height), or "" (no Size: filled shapes, groups)
    readonly property string sizeKind: {
        const t = optsType, st = shownStyle;
        if (t === "arrow" || t === "line" || t === "brush")
            return "stroke";
        if (t === "rect")
            return st.boxStyle === "blur" ? "blur" : st.boxStyle === "fill" ? "" : "stroke";
        if (t === "ellipse")
            return st.circleFill ? "" : "stroke";
        if (t === "text" || t === "marker")
            return t;
        if (t === "highlight")
            return tool === "highlight" && st.highlightLine ? "highlight" : "";
        if (t === "eraser")
            return st.eraserMode === "pixels" ? "eraser" : "";
        return "";
    }
    readonly property string sizeKey: ({ "stroke": strokeKeys[optsType] || "", "blur": "blurSize", "text": "textSize", "marker": "markerSize", "highlight": "highlightSize", "eraser": "eraserSize" })[sizeKind] || ""
    // Smallest and largest size per kind, in pixels
    readonly property var sizeRange: ({ "stroke": [1, 40], "blur": [1, 40], "text": [6, 120], "marker": [10, 120], "highlight": [4, 80], "eraser": [2, 200] })[sizeKind] || [1, 40]
    readonly property real shownSize: sizeKey ? Number(shownStyle[sizeKey]) || sizeRange[0] : 0
    onSizeKindChanged: {
        if (!sizeKind && sizeOpen)
            sizeToggled(false);
    }

    // [ and ], the wheel on the Size pill: one pixel smaller or bigger
    function stepSize(d) {
        if (!sizeKey)
            return ;
        const v = Math.max(sizeRange[0], Math.min(sizeRange[1], Math.round(shownSize) + d));
        if (v !== Math.round(shownSize))
            styleEdited(sizeKey, v, true);
    }
    readonly property bool colourShown: optsType === "arrow" || optsType === "line" || optsType === "brush" || optsType === "text" || optsType === "marker" || optsType === "highlight" || optsType === "ellipse" || optsType === "group" || (optsType === "rect" && shownStyle.boxStyle !== "blur")
    onColourShownChanged: {
        if (!colourShown && colourOpen)
            colourToggled(false);
    }

    // Shift on an arrow or a line: the free end (x, y) snapped to the
    // nearest 45° step round the fixed one (ax, ay): level, upright or
    // diagonal. The end is where the pointer falls on that direction.
    function axisSnap(ax, ay, x, y) {
        if (!editor.shiftHeld)
            return Qt.point(x, y);
        const dx = x - ax, dy = y - ay;
        const a = Math.round(Math.atan2(dy, dx) / (Math.PI / 4)) * (Math.PI / 4);
        const ux = Math.round(Math.cos(a) * 1e6) / 1e6, uy = Math.round(Math.sin(a) * 1e6) / 1e6;
        const d = dx * ux + dy * uy;
        return Qt.point(ax + d * ux, ay + d * uy);
    }

    function makeOp(x1, y1, x2, y2) {
        const st = editor.style, c = st.colour, s = strokeFor(editor.tool);
        if (editor.tool === "arrow" || editor.tool === "line") {
            const e = axisSnap(x1, y1, x2, y2);
            x2 = e.x;
            y2 = e.y;
        }
        if (editor.tool === "marker")
            return markerOp(x2, y2, editor.nextMarker, c);
        if (editor.tool === "ellipse") {
            let w = x2 - x1, h = y2 - y1;
            if (editor.shiftHeld) {
                // A circle: the longer side wins, each keeps its direction
                const m = Math.max(Math.abs(w), Math.abs(h));
                w = (w < 0 ? -1 : 1) * m;
                h = (h < 0 ? -1 : 1) * m;
            }
            const op = { t: "ellipse", x: x1, y: y1, w: w, h: h, c: c, s: s };
            if (st.circleFill)
                op.f = "fill";
            return op;
        }
        if (editor.tool === "highlight") {
            const hc = highlightColour(c);
            // Line: a band along the drag, on the line the press was on
            if (st.highlightLine)
                return { t: "highlight", x: Math.min(x1, x2), y: y1 - editor.highlightHeight / 2, w: Math.abs(x2 - x1), h: editor.highlightHeight, c: hc };
            return { t: "highlight", x: Math.min(x1, x2), y: Math.min(y1, y2), w: Math.abs(x2 - x1), h: Math.abs(y2 - y1), c: hc };
        }
        if (editor.tool === "rect") {
            const op = { t: "rect", x: x1, y: y1, w: x2 - x1, h: y2 - y1, c: c, s: s };
            if (st.boxRound)
                op.r = editor.radius;
            if (st.boxStyle === "fill" || st.boxStyle === "blur") {
                op.f = st.boxStyle;
                op.b = editor.blurStrength;
            }
            return op;
        }
        if (editor.tool === "line") {
            const op = { t: "line", x1: x1, y1: y1, x2: x2, y2: y2, c: c, s: s };
            if (st.lineRound)
                op.r = true;
            return op;
        }
        const op = { t: "arrow", x1: x1, y1: y1, x2: x2, y2: y2, c: c, s: s };
        if (st.arrowRound)
            op.r = true;
        if (st.arrowOpen)
            op.o = true;
        return op;
    }

    // A numbered marker centred on (x, y). The number shrinks as it grows
    // longer, so it stays inside the circle; it is black or white, whichever
    // stands out on the colour (qss-edit draws it from these fields).
    function markerOp(x, y, n, c) {
        const d = editor.markerSize;
        return { t: "marker", x: x, y: y, d: d, n: n, c: c, tc: markerInk(c), size: Math.round(d * (n < 10 ? 0.55 : n < 100 ? 0.48 : 0.36)) };
    }

    // The colour at the highlighter's opacity ("#rrggbbaa")
    function highlightColour(hex) {
        const a = Math.round(Math.max(0, Math.min(1, editor.highlightOpacity)) * 255);
        return hex.substr(0, 7) + (a < 16 ? "0" : "") + a.toString(16);
    }

    function markerInk(hex) {
        const n = (i) => parseInt(hex.substr(i, 2), 16) / 255;
        return 0.2126 * n(1) + 0.7152 * n(3) + 0.0722 * n(5) > 0.5 ? "#000000ff" : "#ffffffff";
    }

    // "#rrggbb[aa]" to a colour
    function qcol(h) {
        if (!h || h.length < 7)
            return "transparent";
        const n = (i) => parseInt(h.substr(i, 2), 16) / 255;
        return Qt.rgba(n(1), n(3), n(5), h.length > 7 ? n(7) : 1);
    }

    // A text op for qss-edit: the box around the text (padding included),
    // the first baseline and the line spacing, as Qt laid it out
    function textOp(t, cw, ch, bl, lines) {
        const op = {
            "t": "text",
            "x": t.x,
            "y": t.y,
            "w": Math.ceil(cw) + 2 * textPadX,
            "h": Math.ceil(ch) + 2 * textPadY,
            "text": t.text,
            "c": t.c,
            "size": typeSize,
            "bl": bl,
            "lh": ch / lines,
            "px": textPadX,
            "py": textPadY
        };
        if (t.bc) {
            op.bc = t.bc;
            op.r = editor.radius;
        }
        return op;
    }

    // Topmost text whose box holds (x, y), -1 if none
    function hitText(x, y) {
        for (let i = editor.ops.length - 1; i >= 0; i--) {
            const op = editor.ops[i];
            if (op.t === "text" && x >= op.x && x <= op.x + op.w && y >= op.y && y <= op.y + op.h)
                return i;
        }
        return -1;
    }

    // An arrow or a line: two ends, no box around it
    function isSegment(op) {
        return op !== null && (op.t === "arrow" || op.t === "line");
    }

    // A brush stroke from its points ([x, y] pairs, flattened as qss-edit
    // reads them)
    function brushOp(pts) {
        const op = { t: "brush", p: smoothed(pts, editor.smoothPasses), c: editor.style.colour, s: strokeFor("brush") };
        if (editor.style.brushRound)
            op.r = true;
        return op;
    }

    // Hand jitter out of a stroke: each point moves to the mean of itself
    // and its two neighbours on each side, `passes` times; the ends stay put
    function smoothed(p, passes) {
        let a = p.slice();
        const n = a.length / 2;
        if (n < 5)
            return a;
        for (let k = 0; k < passes; k++) {
            const b = a.slice();
            for (let i = 1; i < n - 1; i++) {
                const r = Math.min(2, i, n - 1 - i);
                let sx = 0, sy = 0;
                for (let j = -r; j <= r; j++) {
                    sx += a[2 * (i + j)];
                    sy += a[2 * (i + j) + 1];
                }
                b[2 * i] = Math.round(sx / (2 * r + 1) * 10) / 10;
                b[2 * i + 1] = Math.round(sy / (2 * r + 1) * 10) / 10;
            }
            a = b;
        }
        return a;
    }

    // A stroke close enough to its chord to mean a straight line: no point
    // further from it than 12 % of its length (at least 10 px allowed)
    function nearlyStraight(p) {
        const n = p.length;
        if (n < 4)
            return false;
        const x1 = p[0], y1 = p[1], x2 = p[n - 2], y2 = p[n - 1];
        const len = Math.hypot(x2 - x1, y2 - y1);
        if (len < 20)
            return false;
        const tol = Math.max(10, len * 0.12);
        for (let i = 0; i < n; i += 2) {
            if (distToSegment(p[i], p[i + 1], x1, y1, x2, y2) > tol)
                return false;
        }
        return true;
    }

    // The straight line a held stroke snaps to (round ends, like the brush)
    function straightOp(x1, y1, x2, y2) {
        const op = { t: "line", x1: x1, y1: y1, x2: x2, y2: y2, c: editor.style.colour, s: strokeFor("brush") };
        // Ends like the brush's
        if (editor.style.brushRound)
            op.r = true;
        return op;
    }

    function distToSegment(px, py, x1, y1, x2, y2) {
        const dx = x2 - x1, dy = y2 - y1;
        const l2 = dx * dx + dy * dy;
        const t = l2 > 0 ? Math.max(0, Math.min(1, ((px - x1) * dx + (py - y1) * dy) / l2)) : 0;
        return Math.hypot(px - x1 - t * dx, py - y1 - t * dy);
    }

    // A box's edges, whatever way it was dragged (a brush stroke: its points')
    function bounds(op) {
        if (op.t === "marker")
            return { l: op.x - op.d / 2, t: op.y - op.d / 2, r: op.x + op.d / 2, b: op.y + op.d / 2 };
        if (op.t === "brush" || op.t === "erase") {
            // Kept per stroke (a changed op is a new object): every slot asks
            // for these on each change, and a long stroke has many points.
            // Cached as a hidden property, not in a WeakMap: Qt's WeakMap can
            // read freed keys after garbage collection and crash.
            let b = op.__bounds;
            if (!b) {
                b = { l: Infinity, t: Infinity, r: -Infinity, b: -Infinity };
                for (let i = 0; i < op.p.length; i += 2) {
                    b.l = Math.min(b.l, op.p[i]);
                    b.r = Math.max(b.r, op.p[i]);
                    b.t = Math.min(b.t, op.p[i + 1]);
                    b.b = Math.max(b.b, op.p[i + 1]);
                }
                Object.defineProperty(op, "__bounds", { value: b, enumerable: false });
            }
            return Object.assign({}, b);
        }
        return { l: Math.min(op.x, op.x + op.w), t: Math.min(op.y, op.y + op.h), r: Math.max(op.x, op.x + op.w), b: Math.max(op.y, op.y + op.h) };
    }

    // The box a shape takes up, line width included (arrows and lines too)
    function extent(op) {
        const w = (op.s || 0) / 2;
        if (isSegment(op))
            return { l: Math.min(op.x1, op.x2) - w, t: Math.min(op.y1, op.y2) - w, r: Math.max(op.x1, op.x2) + w, b: Math.max(op.y1, op.y2) + w };
        const b = bounds(op);
        return { l: b.l - w, t: b.t - w, r: b.r + w, b: b.b + w };
    }

    // Does the segment cross the box r (or lie in it)? Liang-Barsky clipping.
    function segmentInBox(x1, y1, x2, y2, r) {
        const dx = x2 - x1, dy = y2 - y1;
        let t0 = 0, t1 = 1;
        const p = [-dx, dx, -dy, dy], q = [x1 - r.l, r.r - x1, y1 - r.t, r.b - y1];
        for (let i = 0; i < 4; i++) {
            if (p[i] === 0) {
                if (q[i] < 0)
                    return false;
            } else {
                const t = q[i] / p[i];
                if (p[i] < 0)
                    t0 = Math.max(t0, t);
                else
                    t1 = Math.min(t1, t);
            }
        }
        return t0 <= t1;
    }

    // Shapes a selection box touches (a segment by its line, not its box)
    function inBand(r) {
        const out = [];
        for (let i = 0; i < ops.length; i++) {
            const op = ops[i];
            if (op.t === "erase")
                continue;
            const e = extent(op);
            if (e.r < r.l || e.l > r.r || e.b < r.t || e.t > r.b)
                continue;
            if (isSegment(op) && !segmentInBox(op.x1, op.y1, op.x2, op.y2, r))
                continue;
            out.push(i);
        }
        return out;
    }

    // Topmost shape whose line is within 7 px of (x, y), -1 if none.
    // A box is picked by its outline, so shapes inside it stay reachable.
    function hitShape(x, y) {
        for (let i = editor.ops.length - 1; i >= 0; i--) {
            const op = editor.ops[i];
            // Pixel eraser strokes can't be picked
            if (op.t === "erase")
                continue;
            const tol = 7 + (op.s || 0) / 2;
            if (op.t === "marker") {
                if (Math.hypot(x - op.x, y - op.y) <= op.d / 2 + 4)
                    return i;
            } else if (op.t === "ellipse") {
                // By its outline (roughly: how far off the ellipse, scaled
                // to its radii), or anywhere inside a filled one
                const b = bounds(op), rx = (b.r - b.l) / 2, ry = (b.b - b.t) / 2;
                const k = Math.hypot((x - b.l - rx) / Math.max(rx, 1), (y - b.t - ry) / Math.max(ry, 1));
                const off = Math.abs(k - 1) * Math.min(rx, ry);
                if (off <= tol || (op.f && k <= 1))
                    return i;
            } else if (op.t === "text") {
                if (x >= op.x - 4 && x <= op.x + op.w + 4 && y >= op.y - 4 && y <= op.y + op.h + 4)
                    return i;
            } else if (editor.isSegment(op)) {
                if (distToSegment(x, y, op.x1, op.y1, op.x2, op.y2) <= tol)
                    return i;
            } else if (op.t === "brush") {
                // By the stroke, like satty (its curves stay within half a
                // segment of the straight lines between the points)
                const p = op.p;
                for (let k = 0; k + 3 < p.length; k += 2) {
                    if (distToSegment(x, y, p[k], p[k + 1], p[k + 2], p[k + 3]) <= tol)
                        return i;
                }
            } else {
                const b = bounds(op);
                const inOuter = x >= b.l - tol && x <= b.r + tol && y >= b.t - tol && y <= b.b + tol;
                // A filled, blurred or highlight box is picked anywhere inside
                const inInner = !op.f && op.t !== "highlight" && x > b.l + tol && x < b.r - tol && y > b.t + tol && y < b.b - tol;
                if (inOuter && !inInner)
                    return i;
            }
        }
        return -1;
    }

    // Resize handles: an arrow's two ends, a box's corners and edge middles
    function handles(op) {
        if (!op || op.t === "text" || op.t === "marker")
            return [];
        if (editor.isSegment(op))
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
        if (editor.isSegment(o)) {
            o.x1 += dx;
            o.y1 += dy;
            o.x2 += dx;
            o.y2 += dy;
        } else if (o.t === "brush" || o.t === "erase") {
            o.p = o.p.map((v, k) => v + (k % 2 ? dy : dx));
        } else {
            o.x += dx;
            o.y += dy;
        }
        return o;
    }

    // op with handle h dragged by (dx, dy). A box's edges may cross over.
    function resized(op, h, dx, dy) {
        const o = Object.assign({}, op);
        if (editor.isSegment(o)) {
            if (h === "p1") {
                const e = axisSnap(o.x2, o.y2, o.x1 + dx, o.y1 + dy);
                o.x1 = e.x;
                o.y1 = e.y;
            } else {
                const e = axisSnap(o.x1, o.y1, o.x2 + dx, o.y2 + dy);
                o.x2 = e.x;
                o.y2 = e.y;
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
        // Shift on a corner: keep the shape's proportions, anchored at the
        // opposite corner; the bigger of the two moves sets the size
        if (editor.shiftHeld && h.length === 2) {
            const ob = bounds(op), ow = ob.r - ob.l, oh = ob.b - ob.t;
            if (ow > 0 && oh > 0) {
                const ax = h.includes("l") ? b.r : b.l, ay = h.includes("t") ? b.b : b.t;
                const mx = h.includes("l") ? b.l : b.r, my = h.includes("t") ? b.t : b.b;
                const k = Math.max(Math.abs(mx - ax) / ow, Math.abs(my - ay) / oh);
                // Each side keeps which way it points from the anchor (so a
                // drag past it still flips the box)
                const nx = ax + (mx - ax < 0 ? -1 : 1) * k * ow, ny = ay + (my - ay < 0 ? -1 : 1) * k * oh;
                if (h.includes("l"))
                    b.l = nx;
                else
                    b.r = nx;
                if (h.includes("t"))
                    b.t = ny;
                else
                    b.b = ny;
            }
        }
        if (o.t === "brush") {
            // Scale the stroke to the new box (it flips if edges cross)
            const ob = bounds(op);
            const fx = ob.r > ob.l ? (b.r - b.l) / (ob.r - ob.l) : 1;
            const fy = ob.b > ob.t ? (b.b - b.t) / (ob.b - ob.t) : 1;
            o.p = op.p.map((v, k) => k % 2 ? b.t + (v - ob.t) * fy : b.l + (v - ob.l) * fx);
            return o;
        }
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
        if (op.t === "marker")
            return false;
        if (op.t === "brush") {
            let len = 0;
            for (let k = 0; k + 3 < op.p.length; k += 2)
                len += Math.hypot(op.p[k + 2] - op.p[k], op.p[k + 3] - op.p[k + 1]);
            return len < 3;
        }
        if (op.t === "rect" || op.t === "highlight" || op.t === "ellipse")
            return Math.abs(op.w) < 3 || Math.abs(op.h) < 3;
        return Math.hypot(op.x2 - op.x1, op.y2 - op.y1) < 5;
    }

    component Annotation: Item {
        id: shape

        property var op: null
        // The frozen screen and where the area's corner is on it (blur boxes)
        property Item backdrop: null
        property real originX: 0
        property real originY: 0

        function qcolor(h) {
            if (!h)
                return "transparent";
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
                "start": Qt.point(x1, y1),
                "shaftEnd": Qt.point(x2 - ux * head * 0.7, y2 - uy * head * 0.7),
                "head": [Qt.point(x2, y2), Qt.point(bx + nx * half, by + ny * half), Qt.point(bx - nx * half, by - ny * half)],
                // A rounded head's corners are cut a fifth of its length (head_cut)
                "cut": head * 0.2
            };
        }

        // Same as open_head (and open_head_path) in scripts/edit.rs: two arms
        // 3 x width + 8 long along the arrow (at most half of it), 37 degrees
        // either side, the tip set back so the stroke ends at (x2, y2);
        // rounded, the tip is a curve cut a fifth of an arm. The SVG path and
        // where the shaft stops, null for an arrow under 1 px.
        function openHead(x1, y1, x2, y2, w, round) {
            const dx = x2 - x1, dy = y2 - y1;
            const len = Math.hypot(dx, dy);
            if (len < 1)
                return null;
            const ux = dx / len, uy = dy / len, nx = -uy, ny = ux;
            const cos = 0.8, sin = 0.6;
            const head = Math.min(w * 3 + 8, len * 0.5);
            const arm = head / cos;
            const cut = round ? arm * 0.2 : 0;
            const back = round ? w / 2 - cut * cos / 2 : w / (2 * sin);
            const tx = x2 - ux * back, ty = y2 - uy * back;
            const side = (k) => Qt.point(tx - ux * head + nx * k * head * 0.75, ty - uy * head + ny * k * head * 0.75);
            const l = side(1), r = side(-1);
            const f = (v) => v.toFixed(2);
            let d = `M ${f(l.x)} ${f(l.y)}`;
            if (cut > 0) {
                const toward = (o) => {
                    const dd = Math.hypot(o.x - tx, o.y - ty);
                    return dd > 0 ? Qt.point(tx + (o.x - tx) * cut / dd, ty + (o.y - ty) * cut / dd) : Qt.point(tx, ty);
                };
                const a = toward(l), b = toward(r);
                d += ` L ${f(a.x)} ${f(a.y)} Q ${f(tx)} ${f(ty)} ${f(b.x)} ${f(b.y)}`;
            } else {
                d += ` L ${f(tx)} ${f(ty)}`;
            }
            d += ` L ${f(r.x)} ${f(r.y)}`;
            const mid = cut * cos / 2;
            return { "path": d, "shaftEnd": Qt.point(tx - ux * mid, ty - uy * mid) };
        }

        // Same as rounded_polygon in scripts/edit.rs: each corner cut `cut`
        // along its edges (at most half an edge), joined by a curve through it
        function roundedPath(pts, cut) {
            const n = pts.length;
            const f = (v) => Math.round(v * 1000) / 1000;
            const corner = (i) => {
                const v = pts[i], p = pts[(i + n - 1) % n], q = pts[(i + 1) % n];
                const toward = (o) => {
                    const len = Math.hypot(o.x - v.x, o.y - v.y);
                    const c = Math.min(cut, len / 2);
                    return len > 0 ? Qt.point(v.x + (o.x - v.x) * c / len, v.y + (o.y - v.y) * c / len) : v;
                };
                return [toward(p), v, toward(q)];
            };
            const s0 = corner(0)[2];
            let d = `M ${f(s0.x)} ${f(s0.y)}`;
            for (let k = 1; k <= n; k++) {
                const c = corner(k % n);
                d += ` L ${f(c[0].x)} ${f(c[0].y)} Q ${f(c[1].x)} ${f(c[1].y)} ${f(c[2].x)} ${f(c[2].y)}`;
            }
            return d + " Z";
        }

        // Same as brush_path in scripts/edit.rs: a curve through each point to
        // the midpoint of the next segment, straight at both ends
        function brushPath(p) {
            const n = p.length / 2;
            if (n < 2)
                return "";
            const f = (v) => Math.round(v * 1000) / 1000;
            let d = `M ${f(p[0])} ${f(p[1])}`;
            for (let i = 1; i < n - 1; i++)
                d += ` Q ${f(p[2 * i])} ${f(p[2 * i + 1])} ${f((p[2 * i] + p[2 * i + 2]) / 2)} ${f((p[2 * i + 1] + p[2 * i + 3]) / 2)}`;
            return d + ` L ${f(p[2 * n - 2])} ${f(p[2 * n - 1])}`;
        }

        readonly property bool isArrow: op !== null && op.t === "arrow"
        readonly property bool isBrush: op !== null && op.t === "brush"
        readonly property bool isLine: op !== null && op.t === "line"
        readonly property bool isText: op !== null && op.t === "text"
        readonly property bool isMarker: op !== null && op.t === "marker"
        readonly property bool isHighlight: op !== null && op.t === "highlight"
        readonly property bool isEllipse: op !== null && op.t === "ellipse"
        readonly property bool ellipseFill: isEllipse && op.f === "fill"
        property string fontFamily: "sans-serif"
        readonly property string strokePath: isBrush ? shape.brushPath(op.p) : ""
        readonly property bool isRect: op !== null && op.t === "rect"
        readonly property bool isOpen: isArrow && !!op.o
        readonly property bool isFill: isRect && op.f === "fill"
        readonly property bool isBlur: isRect && op.f === "blur"
        readonly property bool rounded: op !== null && !!op.r
        readonly property var geo: isArrow ? shape.arrowGeometry(op.x1, op.y1, op.x2, op.y2, op.s) : null
        readonly property var openGeo: isOpen ? shape.openHead(op.x1, op.y1, op.x2, op.y2, op.s, rounded) : null
        readonly property color col: op ? shape.qcolor(op.c) : "transparent"
        readonly property real sw: op && op.s !== undefined ? op.s : 0
        // A box's edges, whatever way it was dragged
        readonly property var box: isRect ? ({
            "l": Math.min(op.x, op.x + op.w),
            "t": Math.min(op.y, op.y + op.h),
            "r": Math.max(op.x, op.x + op.w),
            "b": Math.max(op.y, op.y + op.h)
        }) : null
        readonly property string textBoxPath: isText && op.bc ? shape.roundedPath([Qt.point(op.x, op.y), Qt.point(op.x + op.w, op.y), Qt.point(op.x + op.w, op.y + op.h), Qt.point(op.x, op.y + op.h)], Math.min(op.r || 0, op.w / 2, op.h / 2)) : ""
        readonly property string boxPath: box && !isBlur ? shape.roundedPath([Qt.point(box.l, box.t), Qt.point(box.r, box.t), Qt.point(box.r, box.b), Qt.point(box.l, box.b)], op.r || 0) : ""
        readonly property string headPath: geo && !isOpen ? shape.roundedPath(geo.head, rounded ? geo.cut : 0) : ""

        anchors.fill: parent

        Shape {
            anchors.fill: parent
            preferredRendererType: Shape.CurveRenderer

            // Arrow shaft (to the tip under an open head)
            ShapePath {
                strokeColor: shape.geo ? shape.col : "transparent"
                strokeWidth: shape.sw
                fillColor: "transparent"
                capStyle: ShapePath.RoundCap

                PathPolyline {
                    path: shape.geo ? [shape.geo.start, shape.openGeo ? shape.openGeo.shaftEnd : shape.geo.shaftEnd] : []
                }

            }

            // Filled arrow head
            ShapePath {
                strokeColor: "transparent"
                strokeWidth: 0
                fillColor: shape.headPath ? shape.col : "transparent"

                PathSvg {
                    path: shape.headPath
                }

            }

            // Open arrow head: two lines from the tip
            ShapePath {
                strokeColor: shape.openGeo ? shape.col : "transparent"
                strokeWidth: shape.sw
                fillColor: "transparent"
                joinStyle: shape.rounded ? ShapePath.RoundJoin : ShapePath.MiterJoin
                capStyle: shape.rounded ? ShapePath.RoundCap : ShapePath.FlatCap

                PathSvg {
                    path: shape.openGeo ? shape.openGeo.path : ""
                }

            }

            // Text background box
            ShapePath {
                strokeColor: "transparent"
                strokeWidth: 0
                fillColor: shape.textBoxPath ? shape.qcolor(shape.op.bc) : "transparent"

                PathSvg {
                    path: shape.textBoxPath
                }

            }

            // Line: round or flat ends
            ShapePath {
                strokeColor: shape.isLine ? shape.col : "transparent"
                strokeWidth: shape.sw
                fillColor: "transparent"
                capStyle: shape.rounded ? ShapePath.RoundCap : ShapePath.FlatCap

                PathPolyline {
                    path: shape.isLine ? [Qt.point(shape.op.x1, shape.op.y1), Qt.point(shape.op.x2, shape.op.y2)] : []
                }

            }

            // Brush stroke
            ShapePath {
                strokeColor: shape.strokePath ? shape.col : "transparent"
                strokeWidth: shape.sw
                fillColor: "transparent"
                capStyle: shape.rounded ? ShapePath.RoundCap : ShapePath.FlatCap
                joinStyle: shape.rounded ? ShapePath.RoundJoin : ShapePath.BevelJoin

                PathSvg {
                    path: shape.strokePath
                }

            }

            // Circle: outline or filled
            ShapePath {
                strokeColor: shape.isEllipse && !shape.ellipseFill ? shape.col : "transparent"
                strokeWidth: shape.sw
                fillColor: shape.ellipseFill ? shape.col : "transparent"

                PathAngleArc {
                    centerX: shape.isEllipse ? shape.op.x + shape.op.w / 2 : 0
                    centerY: shape.isEllipse ? shape.op.y + shape.op.h / 2 : 0
                    radiusX: shape.isEllipse ? Math.abs(shape.op.w) / 2 : 0
                    radiusY: shape.isEllipse ? Math.abs(shape.op.h) / 2 : 0
                    startAngle: 0
                    sweepAngle: 360
                }

            }

            // Box: outline or filled
            ShapePath {
                strokeColor: shape.boxPath && !shape.isFill ? shape.col : "transparent"
                strokeWidth: shape.sw
                fillColor: shape.isFill ? shape.col : "transparent"
                joinStyle: shape.rounded ? ShapePath.RoundJoin : ShapePath.MiterJoin

                PathSvg {
                    path: shape.boxPath
                }

            }

        }

        // Text, laid out by Qt the way EditLayer measured it (textOp)
        Text {
            visible: shape.isText
            x: shape.isText ? shape.op.x + shape.op.px : 0
            y: shape.isText ? shape.op.y + shape.op.py : 0
            text: shape.isText ? shape.op.text : ""
            textFormat: Text.PlainText
            color: shape.col
            font.family: shape.fontFamily
            font.pixelSize: shape.isText ? shape.op.size : 12
            font.weight: Font.Bold
        }

        // Highlight: a translucent box (its colour carries the opacity)
        Rectangle {
            visible: shape.isHighlight
            x: shape.isHighlight ? shape.op.x : 0
            y: shape.isHighlight ? shape.op.y : 0
            width: shape.isHighlight ? shape.op.w : 0
            height: shape.isHighlight ? shape.op.h : 0
            color: shape.col
        }

        // Numbered marker: the circle, then the number centred by its ink
        // (tightBoundingRect), the way qss-edit centres it
        Rectangle {
            visible: shape.isMarker
            x: shape.isMarker ? shape.op.x - shape.op.d / 2 : 0
            y: shape.isMarker ? shape.op.y - shape.op.d / 2 : 0
            width: shape.isMarker ? shape.op.d : 0
            height: width
            radius: width / 2
            color: shape.col
            antialiasing: true
        }

        Text {
            id: markerNum

            readonly property rect ink: markerFm.tightBoundingRect(text)
            property FontMetrics markerFm: FontMetrics {
                font: markerNum.font
            }

            visible: shape.isMarker
            text: shape.isMarker ? String(shape.op.n) : ""
            color: shape.isMarker ? shape.qcolor(shape.op.tc) : "transparent"
            font.family: shape.fontFamily
            font.pixelSize: shape.isMarker ? shape.op.size : 12
            font.weight: Font.Bold
            x: shape.isMarker ? shape.op.x - ink.x - ink.width / 2 : 0
            y: shape.isMarker ? shape.op.y - baselineOffset - ink.y - ink.height / 2 : 0
        }

        // Blur box: the frozen screen under it, blurred (qss-edit blurs the
        // captured image the same way). It reads a margin around the box,
        // so its edges don't fade.
        Item {
            id: blurBox

            readonly property real pad: Math.ceil((shape.op && shape.op.b ? shape.op.b : 8) * 3) + 2

            visible: shape.isBlur
            x: shape.box ? shape.box.l : 0
            y: shape.box ? shape.box.t : 0
            width: shape.box ? shape.box.r - shape.box.l : 0
            height: shape.box ? shape.box.b - shape.box.t : 0
            clip: true

            ShaderEffectSource {
                id: blurSource

                visible: false
                width: blurBox.width + 2 * blurBox.pad
                height: blurBox.height + 2 * blurBox.pad
                sourceItem: shape.isBlur ? shape.backdrop : null
                sourceRect: Qt.rect(shape.originX + blurBox.x - blurBox.pad, shape.originY + blurBox.y - blurBox.pad, width, height)
            }

            Item {
                id: blurMask

                visible: false
                width: blurSource.width
                height: blurSource.height
                layer.enabled: shape.isBlur && shape.rounded

                Rectangle {
                    x: blurBox.pad
                    y: blurBox.pad
                    width: blurBox.width
                    height: blurBox.height
                    radius: shape.op && shape.op.r ? Math.min(shape.op.r, width / 2, height / 2) : 0
                    color: "white"
                }

            }

            MultiEffect {
                x: -blurBox.pad
                y: -blurBox.pad
                width: blurSource.width
                height: blurSource.height
                visible: shape.isBlur && shape.backdrop !== null
                source: blurSource
                autoPaddingEnabled: false
                blurEnabled: true
                blurMax: Math.max(4, Math.min(64, Math.round((shape.op && shape.op.b ? shape.op.b : 8) * 5)))
                blur: 1
                maskEnabled: shape.rounded
                maskSource: blurMask
            }

            // Not frozen: nothing to blur in the preview
            Rectangle {
                anchors.fill: parent
                visible: shape.isBlur && shape.backdrop === null
                radius: shape.op && shape.op.r ? Math.min(shape.op.r, width / 2, height / 2) : 0
                color: Qt.rgba(1, 1, 1, 0.3)
                border.color: Qt.rgba(1, 1, 1, 0.6)
                border.width: 1
            }

        }

    }

    // The shapes, cut to the area (qss-edit cuts them at the image's edge)
    Item {
        visible: !editor.reselecting
        x: editor.ax
        y: editor.ay
        width: editor.aw
        height: editor.ah
        clip: true

        // One slot per shape. Not `model: editor.ops`: every change makes
        // a new list, and a list model rebuilt every slot on each pointer
        // move of a Select drag (75 ms a move with 25 shapes). slotModel
        // only grows or shrinks; each slot takes its shape, and its eraser
        // strokes, only when they really changed.
        Repeater {
            model: slotModel

            // Each shape in its own slot, so eraser strokes drawn after it
            // can rub out its pixels (erase.frag: alpha x (1 - mask))
            delegate: Item {
                id: slot

                required property int index
                // Set by sync(), never bound: a bound var property holds a
                // copy, so each change would look new to every slot
                property var modelData: null
                readonly property bool isErase: modelData !== null && modelData.t === "erase"
                // Eraser strokes drawn after this shape that reach it
                property var erasers: []
                readonly property bool dragging: editor.dragShift !== null && editor.dragShift.ids.indexOf(index) !== -1

                function same(a, b) {
                    return a.length === b.length && a.every((o, k) => o === b[k]);
                }

                function sync() {
                    // A slot being removed has index -1
                    const op = index >= 0 && index < editor.ops.length ? editor.ops[index] : null;
                    if (modelData !== op)
                        modelData = op;
                    // An eraser stroke draws nothing: no shape, no mask
                    const e = op === null || op.t === "erase" ? [] : editor.erasersAfter(index);
                    if (!same(erasers, e))
                        erasers = e;
                }

                onIndexChanged: sync()
                Component.onCompleted: sync()

                Connections {
                    function onOpsChanged() {
                        slot.sync();
                    }

                    target: editor
                }

                // Alt + drag of the area: shapes stay put on screen until it
                // ends; a Select move shifts the shapes it moves
                x: editor.shiftX + (dragging ? editor.dragX : 0)
                y: editor.shiftY + (dragging ? editor.dragY : 0)
                width: editor.aw
                height: editor.ah
                z: index
                // The text being typed shows as its text field instead
                visible: modelData !== null && !(editor.typing && editor.typing.index === index) && !isErase
                layer.enabled: !isErase && (erasers.length > 0 || editor.liveErasing)

                // Every slot is rebuilt when the list changes: an eraser
                // stroke's stays light (no Annotation)
                Loader {
                    anchors.fill: parent
                    active: slot.modelData !== null && !slot.isErase && editor.areaHere

                    sourceComponent: Annotation {
                        fontFamily: editor.textFont
                        op: slot.modelData
                        backdrop: editor.backdrop
                        originX: editor.ax
                        originY: editor.ay
                    }

                }

                // Drawn only into eraseMaskSource (an invisible mask item
                // gives an empty texture)
                EraseMask {
                    id: eraseMask

                    anchors.fill: parent
                    strokes: slot.erasers
                }

                ShaderEffectSource {
                    id: eraseMaskSource

                    width: 1
                    height: 1
                    visible: false
                    sourceItem: eraseMask
                    hideSource: true
                    // A shape being moved slides under the eraser strokes,
                    // which stay where they are (as in the output)
                    sourceRect: slot.dragging ? Qt.rect(editor.dragX, editor.dragY, editor.aw, editor.ah) : Qt.rect(0, 0, 0, 0)
                }

                layer.effect: ShaderEffect {
                    property var maskSource: eraseMaskSource
                    property var liveSource: liveEraseSource

                    fragmentShader: Qt.resolvedUrl("../shaders/erase.frag.qsb")
                }

            }

        }

        // The pixel eraser stroke being drawn, shared by every slot's
        // effect (drawn only into liveEraseSource)
        EraseMask {
            id: liveEraseMask

            width: editor.aw
            height: editor.ah
            live: editor.liveErasing ? editor.current : null
        }

        ShaderEffectSource {
            id: liveEraseSource

            width: 1
            height: 1
            visible: false
            sourceItem: liveEraseMask
            hideSource: true
        }

        Annotation {
            // Above every slot (each has z = its index)
            z: editor.ops.length
            op: editor.current
            visible: editor.current !== null
            fontFamily: editor.textFont
            backdrop: editor.backdrop
            originX: editor.ax
            originY: editor.ay
        }

    }

    // The picked shape (Material You style): a tinted box with a rounded
    // accent outline (a ring round a marker; a soft glow along an arrow or
    // line) and filled accent handles with a white ring: dots at corners and
    // ends, small pills along a box's sides. A handle grows under the
    // pointer. Not cut to the area, so handles on its edge stay whole.
    Item {
        id: selection

        readonly property var op: editor.selectedOp
        readonly property color accent: editor.theme ? editor.theme.accent : "#58a6ff"
        readonly property var b: op && !editor.isSegment(op) ? editor.bounds(op) : null

        x: editor.ax + editor.shiftX + editor.dragX
        y: editor.ay + editor.shiftY + editor.dragY
        visible: op !== null && editor.tool === "select" && !editor.reselecting && editor.areaHere

        // Box (or ring round a marker)
        Rectangle {
            readonly property real pad: selection.op ? (selection.op.s || 0) / 2 + 9 : 0

            visible: selection.b !== null
            x: selection.b ? selection.b.l - pad : 0
            y: selection.b ? selection.b.t - pad : 0
            width: selection.b ? selection.b.r - selection.b.l + 2 * pad : 0
            height: selection.b ? selection.b.b - selection.b.t + 2 * pad : 0
            radius: selection.op && selection.op.t === "marker" ? width / 2 : Math.min(10, width / 2, height / 2)
            color: Qt.rgba(selection.accent.r, selection.accent.g, selection.accent.b, 0.1)
            border.color: selection.accent
            border.width: 1.5
            antialiasing: true
        }

        // Glow along an arrow or a line
        Shape {
            visible: selection.op !== null && editor.isSegment(selection.op)
            preferredRendererType: Shape.CurveRenderer

            ShapePath {
                strokeColor: Qt.rgba(selection.accent.r, selection.accent.g, selection.accent.b, 0.3)
                strokeWidth: selection.op ? (selection.op.s || 0) + 12 : 0
                fillColor: "transparent"
                capStyle: ShapePath.RoundCap

                PathPolyline {
                    path: selection.op && editor.isSegment(selection.op) ? [Qt.point(selection.op.x1, selection.op.y1), Qt.point(selection.op.x2, selection.op.y2)] : []
                }

            }

        }

        Repeater {
            model: editor.handles(selection.op)

            delegate: Item {
                id: handle

                required property var modelData
                // Side handles lie along their edge
                readonly property bool across: modelData.id === "l" || modelData.id === "r"
                readonly property bool along: modelData.id === "t" || modelData.id === "b"
                readonly property bool hot: input.hoverHandle === modelData.id || (input.action === "resize" && input.handle === modelData.id)

                x: modelData.x - width / 2
                y: modelData.y - height / 2
                width: along ? 20 : across ? 8 : 14
                height: across ? 20 : along ? 8 : 14
                scale: hot ? 1.3 : 1

                // Soft shadow under the handle
                Rectangle {
                    x: -1
                    y: 0
                    width: parent.width + 2
                    height: parent.height + 2
                    radius: height < width ? height / 2 : width / 2
                    color: Qt.rgba(0, 0, 0, 0.35)
                    antialiasing: true
                }

                Rectangle {
                    anchors.fill: parent
                    radius: Math.min(width, height) / 2
                    color: selection.accent
                    border.color: "white"
                    border.width: 2
                    antialiasing: true
                }

                Behavior on scale {
                    enabled: editor.theme ? editor.theme.animations : true

                    NumberAnimation {
                        duration: 120
                        easing.type: Easing.OutCubic
                    }

                }

            }

        }

    }

    // Several picked shapes: each its tinted outline (no handles; drag one
    // to move them all), and the selection box while it is dragged
    Item {
        x: editor.ax + editor.shiftX + editor.dragX
        y: editor.ay + editor.shiftY + editor.dragY
        visible: editor.tool === "select" && !editor.reselecting && editor.areaHere

        Repeater {
            model: editor.group

            delegate: Rectangle {
                required property var modelData
                readonly property var op: editor.ops[modelData] || null
                readonly property var e: op ? editor.extent(op) : null
                readonly property color accent: editor.theme ? editor.theme.accent : "#58a6ff"

                visible: e !== null
                x: e ? e.l - 6 : 0
                y: e ? e.t - 6 : 0
                width: e ? e.r - e.l + 12 : 0
                height: e ? e.b - e.t + 12 : 0
                radius: op && op.t === "marker" ? width / 2 : Math.min(8, width / 2, height / 2)
                color: Qt.rgba(accent.r, accent.g, accent.b, 0.1)
                border.color: accent
                border.width: 1.5
                antialiasing: true
            }

        }

        Rectangle {
            readonly property color accent: editor.theme ? editor.theme.accent : "#58a6ff"

            visible: editor.band !== null
            x: editor.band ? editor.band.l : 0
            y: editor.band ? editor.band.t : 0
            width: editor.band ? editor.band.r - editor.band.l : 0
            height: editor.band ? editor.band.b - editor.band.t : 0
            radius: 4
            color: Qt.rgba(accent.r, accent.g, accent.b, 0.15)
            border.color: accent
            border.width: 1
        }

    }

    // The pixel eraser's tip under the pointer
    Rectangle {
        readonly property real size: editor.eraserSize

        visible: editor.tool === "eraser" && editor.style.eraserMode === "pixels" && input.containsMouse && input.inside(input.mouseX, input.mouseY) && !editor.reselecting
        x: input.mouseX - size / 2
        y: input.mouseY - size / 2
        width: size
        height: size
        radius: editor.style.eraserShape === "box" ? 2 : size / 2
        color: "transparent"
        border.color: "white"
        border.width: 1.5

        Rectangle {
            anchors.fill: parent
            anchors.margins: -1.5
            radius: parent.radius + 1.5
            color: "transparent"
            border.color: Qt.rgba(0, 0, 0, 0.6)
            border.width: 1
        }

    }

    MouseArea {
        id: input

        // "": nothing, "draw": a new shape, "move" / "resize": the Select
        // tool on shape `index` (from `orig`, handle `handle`), "erase": an
        // eraser sweep
        property string action: ""
        property real sx: 0
        property real sy: 0
        property int index: -1
        property var orig: null
        property string handle: ""
        property bool changed: false
        // Brush: the stroke's points so far, flattened [x, y, ...]
        property var pts: []
        // Where a press outside the area started (global)
        property real ogx: 0
        property real ogy: 0
        // The picked shape's handle under the pointer ("" = none), so it can grow
        readonly property string hoverHandle: editor.tool === "select" && containsMouse && action === "" ? editor.hitHandle(editor.selectedOp, mouseX - editor.ax, mouseY - editor.ay) : ""
        // Brush: snapped to a straight line (held still at the end)
        property bool straight: false
        // Where the pointer last stopped, for the hold timer
        property real stillX: 0
        property real stillY: 0

        // Held still long enough: a nearly straight stroke becomes a line,
        // and moving on drags its end
        property Timer holdTimer: Timer {
            interval: 600
            onTriggered: {
                if (input.action !== "draw" || editor.tool !== "brush" || input.straight || !editor.straighten)
                    return ;
                if (!editor.nearlyStraight(input.pts))
                    return ;
                input.straight = true;
                editor.drawing(editor.straightOp(input.pts[0], input.pts[1], input.stillX, input.stillY));
            }
        }

        // step: the least distance between kept points (the pixel eraser
        // keeps fewer: its tip is wide)
        function addPoint(x, y, step) {
            const n = pts.length;
            // Keep a point every 2 px: smooth enough, and a long stroke stays small
            if (n >= 2 && Math.hypot(x - pts[n - 2], y - pts[n - 1]) < (step || 2))
                return false;
            pts.push(Math.round(x * 10) / 10, Math.round(y * 10) / 10);
            return true;
        }

        // Eraser: remove every shape the pointer touches between the last
        // spot and (x, y), checked every 3 px so a fast sweep skips nothing
        function eraseTo(x, y) {
            const steps = Math.max(1, Math.ceil(Math.hypot(x - sx, y - sy) / 3));
            for (let k = 1; k <= steps; k++) {
                const px = sx + (x - sx) * k / steps, py = sy + (y - sy) * k / steps;
                let i = editor.hitShape(px, py);
                while (i >= 0) {
                    if (!changed) {
                        // One undo step per sweep
                        changed = true;
                        editor.changeStarted();
                    }
                    editor.erased(i);
                    // Shapes under it at the same spot go too
                    i = editor.hitShape(px, py);
                }
            }
            sx = x;
            sy = y;
        }

        function inside(x, y) {
            return x >= editor.ax && x < editor.ax + editor.aw && y >= editor.ay && y < editor.ay + editor.ah;
        }

        anchors.fill: parent
        hoverEnabled: true
        acceptedButtons: Qt.LeftButton | Qt.RightButton
        cursorShape: {
            const ins = inside(mouseX, mouseY);
            // Outside the area a drag picks a new one (region mode): the
            // region selector's crosshair, also while that drag runs
            const outside = editor.canReselect ? Qt.CrossCursor : Qt.ArrowCursor;
            if (action === "outside")
                return outside;
            if (action === "areaMove")
                return Qt.ClosedHandCursor;
            if (editor.tool === "text")
                return ins ? Qt.IBeamCursor : outside;
            if (editor.tool === "eraser")
                return ins ? Qt.PointingHandCursor : outside;
            if (editor.tool !== "select")
                return ins ? Qt.CrossCursor : outside;
            if (action === "move" || action === "groupMove")
                return Qt.ClosedHandCursor;
            if (action === "resize")
                return editor.handleCursor(handle);
            const lx = mouseX - editor.ax, ly = mouseY - editor.ay;
            const h = editor.hitHandle(editor.selectedOp, lx, ly);
            if (h)
                return editor.handleCursor(h);
            if (!ins)
                return outside;
            return editor.hitShape(lx, ly) >= 0 ? Qt.OpenHandCursor : Qt.ArrowCursor;
        }
        onPressed: (mouse) => {
            editor.shiftHeld = (mouse.modifiers & Qt.ShiftModifier) !== 0;
            if (!editor.area)
                return ;
            if (editor.colourOpen) {
                // A press outside the colour panel closes it, nothing else
                editor.colourToggled(false);
                return ;
            }
            if (mouse.button === Qt.LeftButton && (mouse.modifiers & Qt.AltModifier) && inside(mouse.x, mouse.y)) {
                // Alt + drag: move the area, whatever the tool
                action = "areaMove";
                editor.areaMoved("begin", mouse.x + editor.offsetX, mouse.y + editor.offsetY);
                return ;
            }
            const inText = editor.tool === "text" && mouse.button === Qt.LeftButton && inside(mouse.x, mouse.y);
            if (editor.typing && !inText) {
                // A press anywhere else ends the typing, nothing else
                editor.typingDone();
                return ;
            }
            if (inText) {
                // Text: edit the text under the press, or start a new one
                // there (its first line centred on the press)
                const tx = mouse.x - editor.ax, ty = mouse.y - editor.ay;
                const i = editor.hitText(tx, ty);
                editor.typeAt(i, tx - editor.textPadX, ty - editor.textPadY - fm.height / 2);
                return ;
            }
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
                    if (i >= 0 && (mouse.modifiers & (Qt.ShiftModifier | Qt.ControlModifier))) {
                        // Shift/Ctrl+click: in or out of the picked shapes
                        editor.shapeToggled(i);
                        return ;
                    }
                    if (i >= 0 && editor.group.indexOf(i) !== -1) {
                        // Drag one of the picked shapes: they all move
                        action = "groupMove";
                        orig = editor.group.map((k) => editor.ops[k]);
                        return ;
                    }
                    editor.picked(i);
                    if (i >= 0) {
                        action = "move";
                        index = i;
                        orig = editor.ops[i];
                    } else {
                        // Empty spot: drag a selection box
                        action = "band";
                    }
                    return ;
                }
            }
            if (editor.tool === "eraser" && inside(mouse.x, mouse.y) && editor.style.eraserMode === "pixels") {
                // Pixel eraser: a stroke that rubs out what is under it
                action = "pixelErase";
                pts = [];
                addPoint(lx, ly);
                editor.drawing(editor.eraseOp(pts));
                return ;
            }
            if (editor.tool === "eraser" && inside(mouse.x, mouse.y)) {
                action = "erase";
                eraseTo(lx, ly);
                return ;
            }
            if (!inside(mouse.x, mouse.y)) {
                // Maybe a new area: only once the drag is past minSize
                action = "outside";
                ogx = mouse.x + editor.offsetX;
                ogy = mouse.y + editor.offsetY;
                return ;
            }
            action = "draw";
            if (editor.tool === "brush") {
                pts = [];
                straight = false;
                stillX = sx;
                stillY = sy;
                addPoint(sx, sy);
                holdTimer.restart();
                return ;
            }
            editor.drawing(editor.makeOp(sx, sy, sx, sy));
        }
        onPositionChanged: (mouse) => {
            editor.shiftHeld = (mouse.modifiers & Qt.ShiftModifier) !== 0;
            const lx = mouse.x - editor.ax, ly = mouse.y - editor.ay;
            if (action === "outside") {
                const gx = mouse.x + editor.offsetX, gy = mouse.y + editor.offsetY;
                const m = Math.max(5, editor.minSize);
                if (!editor.reselecting && Math.abs(gx - ogx) >= m && Math.abs(gy - ogy) >= m)
                    editor.reselect("begin", ogx, ogy);
                if (editor.reselecting)
                    editor.reselect("move", gx, gy);
            } else if (action === "erase") {
                eraseTo(lx, ly);
            } else if (action === "areaMove") {
                editor.areaMoved("move", mouse.x + editor.offsetX, mouse.y + editor.offsetY);
            } else if (action === "pixelErase") {
                if (addPoint(lx, ly, Math.max(2, editor.eraserSize / 6)))
                    editor.drawing(editor.eraseOp(pts));
            } else if (action === "draw" && editor.tool === "brush" && straight) {
                editor.drawing(editor.straightOp(pts[0], pts[1], lx, ly));
            } else if (action === "draw" && editor.tool === "brush") {
                // Moved off the spot it stopped at: wait for a new stop
                if (Math.hypot(lx - stillX, ly - stillY) > 3) {
                    stillX = lx;
                    stillY = ly;
                    holdTimer.restart();
                }
                if (addPoint(lx, ly) && pts.length >= 4)
                    editor.drawing(editor.brushOp(pts));
            } else if (action === "draw") {
                editor.drawing(editor.makeOp(sx, sy, lx, ly));
            } else if (action === "band") {
                editor.band = { l: Math.min(sx, lx), t: Math.min(sy, ly), r: Math.max(sx, lx), b: Math.max(sy, ly) };
            } else if (action === "groupMove") {
                const dx = lx - sx, dy = ly - sy;
                if (!changed && (dx !== 0 || dy !== 0)) {
                    changed = true;
                    editor.changeStarted();
                }
                if (changed)
                    editor.moveShown({ "ids": editor.group.slice(), "dx": dx, "dy": dy });
            } else if (action === "move" || action === "resize") {
                const dx = lx - sx, dy = ly - sy;
                if (!changed && (dx !== 0 || dy !== 0)) {
                    // One undo step per drag, and none for a plain click
                    changed = true;
                    editor.changeStarted();
                }
                if (changed && action === "move")
                    editor.moveShown({ "ids": [index], "dx": dx, "dy": dy });
                else if (changed)
                    editor.opChanged(index, editor.resized(orig, handle, dx, dy));
            }
        }

        // A Select move ends: the shapes move for real, once
        function finishMove() {
            const d = editor.dragShift;
            if (!d)
                return ;
            for (let k = 0; k < d.ids.length; k++) {
                const o = action === "groupMove" || d.ids.length > 1 ? orig[k] : orig;
                editor.opChanged(d.ids[k], editor.moved(o, d.dx, d.dy));
            }
            editor.moveShown(null);
        }

        onReleased: (mouse) => {
            editor.shiftHeld = (mouse.modifiers & Qt.ShiftModifier) !== 0;
            const was = action;
            finishMove();
            action = "";
            if (was === "areaMove") {
                editor.areaMoved("end", mouse.x + editor.offsetX, mouse.y + editor.offsetY);
                return ;
            }
            if (was === "pixelErase") {
                addPoint(mouse.x - editor.ax, mouse.y - editor.ay);
                // Nothing drawn yet: nothing to rub out, no undo step
                if (editor.ops.some((o) => o.t !== "erase"))
                    editor.drawn(editor.eraseOp(pts));
                else
                    editor.drawing(null);
                return ;
            }
            if (was === "band") {
                const r = editor.band;
                editor.band = null;
                // A real box picks what it touches; a click on nothing picks nothing
                if (r && (r.r - r.l >= 3 || r.b - r.t >= 3))
                    editor.groupPicked(editor.inBand(r));
                return ;
            }
            if (was === "outside") {
                if (editor.reselecting)
                    editor.reselect("end", mouse.x + editor.offsetX, mouse.y + editor.offsetY);
                return ;
            }
            if (was !== "draw")
                return ;
            const ex = mouse.x - editor.ax, ey = mouse.y - editor.ay;
            holdTimer.stop();
            if (editor.tool === "brush" && straight) {
                straight = false;
                const line = editor.straightOp(pts[0], pts[1], ex, ey);
                if (editor.tooSmall(line))
                    editor.drawing(null);
                else
                    editor.drawn(line);
                return ;
            }
            if (editor.tool === "brush") {
                const n = pts.length;
                if (pts[n - 2] !== Math.round(ex * 10) / 10 || pts[n - 1] !== Math.round(ey * 10) / 10)
                    pts.push(Math.round(ex * 10) / 10, Math.round(ey * 10) / 10);
            }
            const op = editor.tool === "brush" ? editor.brushOp(pts) : editor.makeOp(sx, sy, ex, ey);
            if (op.t === "brush" && pts.length < 4 || editor.tooSmall(op))
                editor.drawing(null);
            else
                editor.drawn(op);
        }
        onCanceled: {
            finishMove();
            if (action === "areaMove")
                editor.areaMoved("cancel", 0, 0);
            editor.band = null;
            if (action === "outside" && editor.reselecting)
                editor.reselect("cancel", 0, 0);
            holdTimer.stop();
            straight = false;
            if (action === "draw" || action === "pixelErase")
                editor.drawing(null);
            action = "";
        }
    }

    FontMetrics {
        id: fm

        font.family: editor.textFont
        font.pixelSize: editor.typeSize
        font.weight: Font.Bold
    }

    // Measures the typed text exactly as the preview's Text lays it out
    Text {
        id: measurer

        visible: false
        text: editor.typing && editor.typing.text ? editor.typing.text : " "
        textFormat: Text.PlainText
        font: fm.font
    }

    // The text field while typing: a pill around it (or its background box)
    Item {
        id: typer

        readonly property var op: editor.typingOp

        visible: editor.typingHere && op !== null
        x: op ? editor.ax + op.x : 0
        y: op ? editor.ay + op.y : 0
        width: op ? op.w : 0
        height: op ? op.h : 0
        onVisibleChanged: {
            // A hidden item keeps keyboard focus in Qt
            if (!visible)
                typeEdit.focus = false;
        }

        Rectangle {
            anchors.fill: parent
            anchors.margins: -3
            radius: editor.typing && editor.typing.bc ? Math.min(editor.radius, height / 2) + 3 : height / 2
            color: editor.typing && editor.typing.bc ? editor.qcol(editor.typing.bc) : Qt.rgba(0, 0, 0, 0.25)
            border.color: editor.theme ? editor.theme.accent : "white"
            border.width: 1.5
        }

        TextEdit {
            id: typeEdit

            // Typing started on a new text: load it and take the keyboard
            property string key: editor.typing ? editor.typing.index + ":" + editor.typing.x + ":" + editor.typing.y : ""

            x: editor.textPadX
            y: editor.textPadY
            textFormat: TextEdit.PlainText
            color: editor.typing ? editor.qcol(editor.typing.c) : "white"
            selectionColor: editor.theme ? editor.theme.accent : "#3070ff"
            font: fm.font
            selectByMouse: true
            onKeyChanged: {
                if (!key || !editor.typingHere)
                    return ;
                text = editor.typing.text;
                cursorPosition = text.length;
                forceActiveFocus();
            }
            onTextChanged: {
                if (activeFocus && editor.typing && text !== editor.typing.text)
                    editor.typedText(text);
            }
            Keys.onPressed: (event) => {
                if (event.key !== Qt.Key_Return && event.key !== Qt.Key_Enter)
                    return ;
                // Enter ends the text, Shift+Enter starts a new line
                if (event.modifiers & Qt.ShiftModifier)
                    insert(cursorPosition, "\n");
                else
                    editor.typingDone();
                event.accepted = true;
            }
        }

    }

    // Toolbar: under the area, else above it, else inside its bottom edge
    Rectangle {
        id: bar

        readonly property real gap: 12

        visible: editor.hasBar && !editor.reselecting
        width: tools.implicitWidth + 12
        height: 40
        radius: height / 2
        color: editor.theme ? editor.theme.barBackground : Qt.rgba(0.05, 0.07, 0.09, 0.75)
        border.color: editor.theme ? editor.theme.barBorder : "transparent"
        border.width: 1
        x: Math.max(10 + editor.leftReserve, Math.min(editor.width - editor.rightReserve - width - 10, editor.ax + editor.aw / 2 - width / 2))
        // With the option pills under it (they move with the bar)
        readonly property real groupHeight: height + (opts.visible ? opts.height + 6 : 0) + (tipTray.shown ? tipTray.height + 2 : 0)

        y: {
            const below = editor.ay + editor.ah + gap;
            if (below + groupHeight <= editor.height - editor.bottomReserve - 10)
                return below;
            const above = editor.ay - editor.labelSpace - gap - groupHeight;
            if (above >= 10 + editor.topReserve)
                return above;
            return Math.max(10 + editor.topReserve, Math.min(editor.height - editor.bottomReserve - groupHeight - 10, editor.ay + editor.ah - groupHeight - gap));
        }

        Row {
            id: tools

            anchors.centerIn: parent
            spacing: 2

            ToolButton {
                theme: editor.theme
                label: "Select"
                icon: "edit-select"
                key: "V"
                tip: "Drag a shape to move it, or its handles to resize it. Delete removes it."
                selected: editor.tool === "select"
                onClicked: editor.toolPicked("select")
            }

            ToolButton {
                theme: editor.theme
                label: "Arrow"
                icon: "edit-arrow"
                key: "A"
                tip: "Drag inside the area to draw an arrow. Hold Shift to keep it level, upright or at 45°."
                selected: editor.tool === "arrow"
                onClicked: editor.toolPicked("arrow")
            }

            ToolButton {
                theme: editor.theme
                label: "Line"
                icon: "edit-line"
                key: "L"
                tip: "Drag inside the area to draw a line. Hold Shift to keep it level, upright or at 45°."
                selected: editor.tool === "line"
                onClicked: editor.toolPicked("line")
            }

            ToolButton {
                theme: editor.theme
                label: "Box"
                icon: "edit-box"
                key: "R"
                tip: "Drag inside the area to draw a box."
                selected: editor.tool === "rect"
                onClicked: editor.toolPicked("rect")
            }

            ToolButton {
                theme: editor.theme
                label: "Circle"
                icon: "edit-circle"
                key: "C"
                tip: "Drag inside the area to draw an ellipse. Hold Shift for a circle."
                selected: editor.tool === "ellipse"
                onClicked: editor.toolPicked("ellipse")
            }

            ToolButton {
                theme: editor.theme
                label: "Brush"
                icon: "edit-brush"
                key: "D"
                tip: "Draw freehand inside the area."
                selected: editor.tool === "brush"
                onClicked: editor.toolPicked("brush")
            }

            ToolButton {
                theme: editor.theme
                label: "Text"
                icon: "edit-text"
                key: "T"
                tip: "Click inside the area to type, or click a text to change it. Enter ends it, Shift+Enter starts a new line."
                selected: editor.tool === "text"
                onClicked: editor.toolPicked("text")
            }

            ToolButton {
                theme: editor.theme
                label: "Highlight"
                icon: "edit-highlight"
                key: "H"
                tip: "Drag to lay a translucent box over something. With Line on, drag along a line of text to mark it."
                selected: editor.tool === "highlight"
                onClicked: editor.toolPicked("highlight")
            }

            ToolButton {
                theme: editor.theme
                label: "Marker"
                icon: "edit-marker"
                key: "M"
                tip: "Click inside the area to place a numbered circle: 1, 2, 3 and on. Drag to place it exactly."
                selected: editor.tool === "marker"
                onClicked: editor.toolPicked("marker")
            }

            ToolButton {
                theme: editor.theme
                label: "Eraser"
                icon: "edit-eraser"
                key: "E"
                tip: "Hold the button and sweep over shapes: each one you touch is removed whole. Undo brings them back."
                selected: editor.tool === "eraser"
                onClicked: editor.toolPicked("eraser")
            }

            ToolButton {
                theme: editor.theme
                label: "Undo"
                icon: "edit-undo"
                iconOnly: true
                key: "Ctrl+Z"
                tip: "Remove the last shape."
                enabled: editor.canUndo
                onClicked: editor.undo()
            }

            ToolButton {
                theme: editor.theme
                label: "Redo"
                icon: "edit-redo"
                iconOnly: true
                key: "Ctrl+Shift+Z"
                tip: "Bring back the last removed shape."
                enabled: editor.canRedo
                onClicked: editor.redo()
            }

            ToolButton {
                theme: editor.theme
                label: "Done"
                icon: "edit-done"
                key: "Enter"
                tip: "Capture the area with the shapes. Drag outside it to pick a new area, Escape to drop it."
                accent: true
                onClicked: editor.done()
            }

        }

    }

    // Options for the current tool (or the picked shape), under the toolbar
    Rectangle {
        id: opts

        visible: bar.visible && editor.optsType !== ""
        width: optRow.implicitWidth + 8
        height: 32
        radius: height / 2
        x: Math.max(10, Math.min(editor.width - width - 10, bar.x + bar.width / 2 - width / 2))
        y: bar.y + bar.height + 6
        color: bar.color
        border.color: bar.border.color
        border.width: 1

        Row {
            id: optRow

            anchors.centerIn: parent
            spacing: 2

            // Dimmed, not hidden, for a blur box: the row never shifts
            OptionPill {
                theme: editor.theme
                visible: editor.optsType !== "eraser"
                enabled: editor.colourShown
                label: "Colour"
                swatch: editor.shownStyle.colour
                tip: "Pick the colour from the palette, a colour square or a hex code."
                selected: editor.colourOpen
                onClicked: editor.colourToggled(!editor.colourOpen)
            }

            OptionPill {
                theme: editor.theme
                readonly property string key: ({ "arrow": "arrowRound", "line": "lineRound", "brush": "brushRound", "rect": "boxRound" })[editor.optsType] || ""

                visible: key !== ""
                label: "Round"
                tip: ({ "arrow": "Round off the arrow head's corners.", "line": "Round off the line's ends.", "brush": "Round off the stroke's ends and bends.", "rect": "Round off the box's corners." })[editor.optsType] || ""
                selected: key ? editor.shownStyle[key] : false
                onClicked: {
                    editor.styleEdited(key, !selected, true);
                }
            }

            OptionPill {
                theme: editor.theme
                visible: editor.optsType === "arrow"
                label: "Open"
                tip: "Draw the head as two lines instead of a filled triangle."
                selected: editor.shownStyle.arrowOpen
                onClicked: editor.styleEdited("arrowOpen", !selected, true)
            }

            OptionPill {
                theme: editor.theme
                // Only while drawing: a drawn highlight is a box either way
                visible: editor.optsType === "highlight" && editor.tool === "highlight"
                label: "Line"
                tip: "Drag along a line of text: a band of fixed height at the line you press on. Off: drag any box."
                selected: !!editor.shownStyle.highlightLine
                onClicked: editor.styleEdited("highlightLine", !selected, true)
            }

            OptionPill {
                theme: editor.theme
                visible: editor.optsType === "text"
                label: "Fill"
                tip: "Put a translucent box behind the text."
                selected: editor.shownStyle.textFill
                onClicked: editor.styleEdited("textFill", !selected, true)
            }

            OptionPill {
                theme: editor.theme
                visible: editor.optsType === "ellipse"
                label: "Fill"
                tip: "Fill the circle with the colour."
                selected: editor.shownStyle.circleFill
                onClicked: editor.styleEdited("circleFill", !selected, true)
            }

            OptionPill {
                theme: editor.theme
                visible: editor.optsType === "rect"
                label: "Fill"
                tip: "Fill the box with the colour."
                selected: editor.shownStyle.boxStyle === "fill"
                onClicked: editor.styleEdited("boxStyle", selected ? "outline" : "fill", true)
            }

            OptionPill {
                theme: editor.theme
                visible: editor.optsType === "rect"
                label: "Blur"
                tip: "Blur what is under the box instead of drawing it."
                selected: editor.shownStyle.boxStyle === "blur"
                onClicked: editor.styleEdited("boxStyle", selected ? "outline" : "blur", true)
            }

            // Eraser: whole shapes (Stroke) or their pixels (Pixels; its
            // tip is picked in the tray that hangs under it)
            OptionPill {
                theme: editor.theme
                visible: editor.optsType === "eraser"
                label: "Stroke"
                tip: "Sweep over shapes: each one you touch goes."
                selected: editor.shownStyle.eraserMode !== "pixels"
                onClicked: editor.styleEdited("eraserMode", "stroke", true)
            }

            OptionPill {
                id: pixelsPill

                theme: editor.theme
                visible: editor.optsType === "eraser"
                label: "Pixels"
                tip: "Rub out the pixels of what you drew, like a real eraser. The screenshot stays."
                selected: editor.shownStyle.eraserMode === "pixels"
                onClicked: editor.styleEdited("eraserMode", "pixels", true)
            }

            // Last, so the row doesn't shift when it comes and goes
            OptionPill {
                theme: editor.theme
                visible: editor.sizeKind !== ""
                label: "Size"
                badge: String(Math.round(editor.shownSize))
                tip: ({ "stroke": "Line width in pixels.", "blur": "How strong the blur is.", "text": "Font size in pixels.", "marker": "Circle size in pixels.", "highlight": "Height of the band in pixels.", "eraser": "Eraser size in pixels." })[editor.sizeKind] || ""
                key: "[ ]"
                selected: editor.sizeOpen
                onClicked: editor.sizeToggled(!editor.sizeOpen)
                onWheeled: (step) => editor.stepSize(step)
            }

        }

    }

    // Colour panel: away from the area if it fits (under the option pills
    // when they are under the area, above the toolbar when it is above),
    // else beside the area and toolbar, else wherever it fits on the monitor
    // The Pixels eraser's tip: a tray hanging from the Pixels pill by a
    // notch, one tile per tip, each a live preview that grows with Size
    Item {
        id: tipTray

        readonly property bool shown: opts.visible && editor.optsType === "eraser" && editor.shownStyle.eraserMode === "pixels"
        readonly property bool animate: !editor.theme || editor.theme.animations
        // Where the Pixels pill's middle is, in the editor
        readonly property real pillCx: opts.x + optRow.x + pixelsPill.x + pixelsPill.width / 2

        visible: opacity > 0
        opacity: shown ? 1 : 0
        width: trayBody.width
        height: trayBody.y + trayBody.height
        x: Math.max(10, Math.min(editor.width - width - 10, pillCx - width / 2))
        y: opts.y + opts.height + 2 + (shown ? 0 : -8)

        Behavior on opacity {
            enabled: tipTray.animate

            NumberAnimation {
                duration: 140
                easing.type: Easing.OutCubic
            }

        }

        Behavior on y {
            enabled: tipTray.animate

            NumberAnimation {
                duration: 180
                easing.type: Easing.OutCubic
            }

        }

        // Presses on the tray never reach the editor beneath
        MouseArea {
            anchors.fill: parent
            acceptedButtons: Qt.AllButtons
            onPressed: (mouse) => mouse.accepted = true
        }

        // The notch, pointing up at the Pixels pill (the body hides its
        // lower half)
        Rectangle {
            width: 12
            height: 12
            rotation: 45
            x: tipTray.pillCx - tipTray.x - width / 2
            y: 1
            color: opts.color
            border.color: opts.border.color
            border.width: 1
        }

        Rectangle {
            id: trayBody

            y: 7
            width: tiles.implicitWidth + 12
            height: tiles.implicitHeight + 12
            radius: 16
            color: opts.color
            border.color: opts.border.color
            border.width: 1

            // Joins the notch to the body: covers the border under it
            Rectangle {
                x: tipTray.pillCx - tipTray.x - width / 2
                y: 0
                width: 14
                height: 2
                color: opts.color
            }

            Row {
                id: tiles

                anchors.centerIn: parent
                spacing: 4

                Repeater {
                    model: [["circle", "Circle", "A round eraser."], ["box", "Box", "A square eraser."]]

                    delegate: Rectangle {
                        id: tile

                        required property var modelData
                        readonly property bool picked: (editor.shownStyle.eraserShape === "box" ? "box" : "circle") === modelData[0]
                        readonly property color accent: editor.theme ? editor.theme.accent : "#58a6ff"
                        readonly property color ink: editor.theme ? editor.theme.barText : "white"
                        // The tip at its size, squeezed into the tile: 2 px
                        // shows as 5, 200 px as 22
                        readonly property real glyph: 5 + 17 * Math.sqrt((Math.max(2, Math.min(200, editor.eraserSize)) - 2) / 198)

                        width: 62
                        height: 50
                        radius: 12
                        color: picked ? Qt.rgba(accent.r, accent.g, accent.b, 0.22) : tileMa.containsMouse ? Qt.rgba(1, 1, 1, 0.08) : "transparent"
                        border.color: picked ? accent : "transparent"
                        border.width: 1

                        Item {
                            width: 24
                            height: 24
                            anchors.horizontalCenter: parent.horizontalCenter
                            y: 5

                            Rectangle {
                                anchors.centerIn: parent
                                width: tile.glyph
                                height: tile.glyph
                                radius: tile.modelData[0] === "circle" ? width / 2 : Math.min(3, width / 4)
                                color: tile.picked ? tile.accent : "transparent"
                                border.color: tile.picked ? tile.accent : tile.ink
                                border.width: 1.5

                                Behavior on width {
                                    enabled: tipTray.animate

                                    NumberAnimation {
                                        duration: 120
                                    }

                                }

                                Behavior on height {
                                    enabled: tipTray.animate

                                    NumberAnimation {
                                        duration: 120
                                    }

                                }

                            }

                        }

                        Text {
                            anchors.horizontalCenter: parent.horizontalCenter
                            anchors.bottom: parent.bottom
                            anchors.bottomMargin: 5
                            text: tile.modelData[1]
                            color: tile.picked ? tile.accent : tile.ink
                            font.pixelSize: 11
                            font.weight: Font.DemiBold
                        }

                        MouseArea {
                            id: tileMa

                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                tileTip.dismiss();
                                editor.styleEdited("eraserShape", tile.modelData[0], true);
                            }
                        }

                        HoverTip {
                            id: tileTip

                            theme: editor.theme
                            title: tile.modelData[1]
                            description: tile.modelData[2]
                            hovering: tileMa.containsMouse
                        }

                    }

                }

            }

        }

    }

    ColourPanel {
        id: colourPanel

        readonly property point spot: editor.panelSpot(width, height)

        visible: opts.visible && editor.colourOpen && editor.colourShown
        theme: editor.theme
        swatches: editor.swatches
        value: editor.shownStyle.colour
        x: spot.x
        y: spot.y
        onPicked: (hex, newStep) => editor.styleEdited("colour", hex, newStep)
        onAccepted: editor.colourToggled(false)
    }

    SizePanel {
        id: sizePanel

        readonly property point spot: editor.panelSpot(width, height)

        visible: opts.visible && editor.sizeOpen && editor.sizeKind !== ""
        theme: editor.theme
        value: editor.shownSize
        from: editor.sizeRange[0]
        to: editor.sizeRange[1]
        x: spot.x
        y: spot.y
        onPicked: (size, newStep) => editor.styleEdited(editor.sizeKey, size, newStep)
    }

    // Where a w x h panel goes (colour, size)
    function panelSpot(w, h) {
        // Under the tip tray when it shows
        const optsBottom = tipTray.shown ? tipTray.y + tipTray.height : opts.y + opts.height;
        const gap = 8, top = 10 + editor.topReserve;
        const bottom = editor.height - editor.bottomReserve - 10;
        const cx = Math.max(10, Math.min(editor.width - w - 10, opts.x + opts.width / 2 - w / 2));
        const groupBelow = bar.y >= editor.ay + editor.ah - 1;
        const groupAbove = optsBottom <= editor.ay + 1;
        if (groupBelow && optsBottom + 6 + h <= bottom)
            return Qt.point(cx, optsBottom + 6);
        if (groupAbove && bar.y - 6 - h >= top)
            return Qt.point(cx, bar.y - 6 - h);
        // Beside: bottom lined up with the option pills
        const y = Math.max(top, Math.min(bottom - h, optsBottom - h));
        const right = Math.max(editor.ax + editor.aw, bar.x + bar.width, opts.x + opts.width) + gap;
        if (right + w <= editor.width - 10)
            return Qt.point(right, y);
        const left = Math.min(editor.ax, bar.x, opts.x) - gap - w;
        if (left >= 10)
            return Qt.point(left, y);
        return Qt.point(cx, Math.max(top, Math.min(bottom - h, optsBottom + 6)));
    }

    // Pixel eraser strokes, opaque, as the mask that rubs a shape out.
    // Same shapes as qss-edit: a round tip is a round-capped stroke, a
    // square one the hulls of the square at each step's ends (square_sweep).
    // A stroke goes in pieces of `chunk` points, each its own Shape: one
    // Shape of hundreds of overlapping squares is slow (Qt resolves every
    // overlap, more for each point), and a long erratic drag stalled.
    // `strokes`: finished strokes. `live`: the stroke being drawn (null =
    // none): its full pieces are made once, only its tail is redrawn.
    component EraseMask: Item {
        id: mask

        property var strokes: []
        property var live: null
        readonly property int chunk: 24
        readonly property var done: strokes.reduce((all, o) => all.concat(split(o)), [])
        // The live stroke's finished pieces (made with createObject, so
        // a new one never rebuilds the others) and its tail
        property var liveObjects: []
        property var liveTail: null

        function f(v) {
            return v.toFixed(2);
        }

        function polyline(p) {
            let d = `M ${f(p[0])} ${f(p[1])}`;
            for (let k = 2; k + 1 < p.length; k += 2)
                d += ` L ${f(p[k])} ${f(p[k + 1])}`;
            // A dot: a tiny line keeps the round caps
            if (p.length === 2)
                d += ` L ${f(p[0] + 0.01)} ${f(p[1])}`;
            return d;
        }

        function hull(pts) {
            pts.sort((a, b) => a[0] - b[0] || a[1] - b[1]);
            const cross = (o, a, b) => (a[0] - o[0]) * (b[1] - o[1]) - (a[1] - o[1]) * (b[0] - o[0]);
            const out = [];
            for (const list of [pts, pts.slice().reverse()]) {
                const start = out.length;
                for (const q of list) {
                    while (out.length >= start + 2 && cross(out[out.length - 2], out[out.length - 1], q) <= 0)
                        out.pop();
                    out.push(q);
                }
                out.pop();
            }
            return out;
        }

        function squareSweep(p, h) {
            const corners = (x, y) => [[x - h, y - h], [x + h, y - h], [x + h, y + h], [x - h, y + h]];
            const poly = (pts) => "M " + pts.map((q) => `${f(q[0])} ${f(q[1])}`).join(" L ") + " Z";
            if (p.length === 2)
                return poly(corners(p[0], p[1]));
            let d = "";
            for (let k = 0; k + 3 < p.length; k += 2)
                d += poly(hull(corners(p[k], p[k + 1]).concat(corners(p[k + 2], p[k + 3])))) + " ";
            return d;
        }

        // Points a to b (not included) of stroke o, as a piece to draw
        function piece(o, a, b) {
            const square = o.shape === "box", p = o.p.slice(2 * a, 2 * b);
            return { "d": square ? squareSweep(p, o.s / 2) : polyline(p), "square": square, "s": o.s };
        }

        // A whole stroke in pieces of `chunk` steps (each starts where the
        // last one ended, so they join)
        function split(o) {
            const n = o.p.length / 2, out = [];
            if (n <= chunk + 1)
                return [piece(o, 0, n)];
            for (let a = 0; a < n - 1; a += chunk)
                out.push(piece(o, a, Math.min(n, a + chunk + 1)));
            return out;
        }

        function dropLive() {
            for (const o of liveObjects)
                o.destroy();
            liveObjects = [];
            liveTail = null;
        }

        onLiveChanged: {
            if (!live) {
                dropLive();
                return ;
            }
            const n = live.p.length / 2;
            // Fewer points than the pieces made: a new stroke
            if (liveObjects.length > 0 && liveObjects.length * chunk >= n)
                dropLive();
            const made = liveObjects.slice();
            while ((made.length + 1) * chunk < n) {
                const k = made.length;
                made.push(pieceComponent.createObject(mask, { "piece": piece(live, k * chunk, (k + 1) * chunk + 1) }));
            }
            liveObjects = made;
            liveTail = piece(live, made.length * chunk, n);
        }
        Component.onDestruction: dropLive()

        Repeater {
            model: mask.done

            delegate: ErasePiece {
                required property var modelData

                piece: modelData
            }

        }

        ErasePiece {
            visible: mask.liveTail !== null
            piece: mask.liveTail
        }

        Component {
            id: pieceComponent

            ErasePiece {
            }

        }

    }

    // One piece of an eraser stroke (see EraseMask), opaque black
    component ErasePiece: Shape {
        id: erasePiece

        property var piece: null
        readonly property bool square: piece !== null && piece.square

        anchors.fill: parent
        preferredRendererType: Shape.CurveRenderer

        ShapePath {
            strokeColor: erasePiece.piece && !erasePiece.square ? "black" : "transparent"
            strokeWidth: erasePiece.piece && !erasePiece.square ? erasePiece.piece.s : 0
            capStyle: ShapePath.RoundCap
            joinStyle: ShapePath.RoundJoin
            fillColor: erasePiece.square ? "black" : "transparent"
            fillRule: ShapePath.WindingFill

            PathSvg {
                path: erasePiece.piece ? erasePiece.piece.d : ""
            }

        }

    }

    // A smaller pill for the options row
    component OptionPill: Rectangle {
        id: pill

        property string label: ""
        property string tip: ""
        // A colour dot before the label ("#rrggbbaa"), or ""
        property string swatch: ""
        // A value after the label (Size: "4"), or ""
        property string badge: ""
        // Key shown in the tip, or ""
        property string key: ""
        property bool selected: false
        property var theme: null

        signal clicked()
        // Mouse wheel over the pill: +1 up, -1 down
        signal wheeled(int step)

        width: pillRow.implicitWidth + 22
        height: 26
        anchors.verticalCenter: parent ? parent.verticalCenter : undefined
        radius: height / 2
        opacity: enabled ? 1 : 0.4
        color: {
            if (!pill.theme)
                return "transparent";
            if (selected)
                return pill.theme.accent;
            return pillMa.containsMouse ? Qt.rgba(1, 1, 1, 0.08) : "transparent";
        }

        Row {
            id: pillRow

            anchors.centerIn: parent
            spacing: 6

            Rectangle {
                visible: pill.swatch !== ""
                anchors.verticalCenter: parent.verticalCenter
                width: 12
                height: 12
                radius: 6
                color: {
                    const h = pill.swatch;
                    if (h.length < 7)
                        return "transparent";
                    const n = (i) => parseInt(h.substr(i, 2), 16) / 255;
                    return Qt.rgba(n(1), n(3), n(5), h.length > 7 ? n(7) : 1);
                }
                border.color: Qt.rgba(1, 1, 1, 0.5)
                border.width: 1
            }

            Text {
                anchors.verticalCenter: parent.verticalCenter
                text: pill.label
                color: pill.theme ? (pill.selected ? pill.theme.accentText : pill.theme.barText) : "white"
                font.pixelSize: 12
                font.weight: Font.DemiBold
            }

            Text {
                visible: pill.badge !== ""
                anchors.verticalCenter: parent.verticalCenter
                text: pill.badge
                color: pill.theme ? (pill.selected ? pill.theme.accentText : pill.theme.barText) : "white"
                opacity: 0.7
                font.pixelSize: 12
                font.weight: Font.DemiBold
            }

        }

        MouseArea {
            id: pillMa

            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: {
                pillTip.dismiss();
                pill.clicked();
            }
            onWheel: (wheel) => pill.wheeled(wheel.angleDelta.y > 0 ? 1 : -1)
        }

        HoverTip {
            id: pillTip

            theme: pill.theme
            title: pill.label
            key: pill.key
            description: pill.tip
            hovering: pillMa.containsMouse
        }

    }

    component ToolButton: Rectangle {
        id: btn

        property string label: ""
        // assets/icons/<icon>.svg (drawn white: colorization keeps its
        // brightness), tinted like the text
        property string icon: ""
        // Just the icon (the tip still names it)
        property bool iconOnly: false
        property string key: ""
        property string tip: ""
        property bool selected: false
        property bool accent: false
        // Inline components can't see the outer ids
        property var theme: null

        signal clicked()

        readonly property color fg: btn.theme ? ((btn.selected || btn.accent) ? btn.theme.accentText : btn.theme.barText) : "white"

        width: iconOnly ? height : content.implicitWidth + 28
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

        Row {
            id: content

            anchors.centerIn: parent
            spacing: 6

            Item {
                visible: btn.icon !== ""
                width: 16
                height: 16
                anchors.verticalCenter: parent.verticalCenter

                Image {
                    id: iconImage

                    anchors.fill: parent
                    source: btn.icon ? Qt.resolvedUrl("../assets/icons/" + btn.icon + ".svg") : ""
                    sourceSize: Qt.size(32, 32)
                    fillMode: Image.PreserveAspectFit
                    smooth: true
                    visible: false
                }

                MultiEffect {
                    anchors.fill: iconImage
                    source: iconImage
                    colorization: 1
                    colorizationColor: btn.fg
                }

            }

            Text {
                visible: !btn.iconOnly
                anchors.verticalCenter: parent.verticalCenter
                text: btn.label
                color: btn.fg
                font.pixelSize: 13
                // One weight for all: picking a tool never shifts the bar
                font.weight: Font.DemiBold
            }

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
