/*
 * This file contains code based on "HyprQuickshot"
 * Original Author: JamDon2 (Copyright 2025)
 * Licensed under the MIT License.
 *
 * Modifications and other code: Copyright (c) 2026 Ronin-CK
 *
 * Copyright (c) 2025 JamDon2
 *
 * Permission is hereby granted, free of charge, to any person obtaining a copy
 * of this software and associated documentation files (the "Software"), to deal
 * in the Software without restriction, including without limitation the rights
 * to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
 * copies of the Software, and to permit persons to whom the Software is
 * furnished to do so, subject to the following conditions:
 *
 * The above copyright notice and this permission notice shall be included in all
 * copies or substantial portions of the Software.
 *
 * THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
 * IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
 * FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
 * AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
 * LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
 * OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
 * SOFTWARE.
 */

import QtQuick
import QtQuick.Shapes

Item {
    id: root

    property real dimOpacity: 0.6
    property real borderRadius: 10
    // Size label colour: pulses between white and this
    property color labelAccent: "#88c0d0"
    // false: plain size label in labelColor, no bands
    property bool labelGradient: true
    property color labelColor: "white"
    // Band speed: 1 = one cycle every 2.4 s
    property real labelGradientSpeed: 1
    property real outlineThickness: 2
    property url fragmentShader: Qt.resolvedUrl("../shaders/dimming.frag.qsb")
    // Shared RegionSelection (global coordinates), common to all monitors.
    required property RegionSelection selection
    // This monitor's top-left corner in global layout coordinates.
    property real offsetX: 0
    property real offsetY: 0
    // This monitor's slice of the shared selection, in local coordinates.
    // May extend past (or lie fully outside) this monitor; the shader and
    // guides simply clip it.
    readonly property real selectionX: selection.selectionX - offsetX
    readonly property real selectionY: selection.selectionY - offsetY
    readonly property real selectionWidth: selection.selectionWidth
    readonly property real selectionHeight: selection.selectionHeight
    readonly property bool canceled: selection.canceled
    readonly property bool selecting: selection.selecting
    // A real drag is on (not just a press): the box and its guides show
    readonly property bool dragging: selection.selecting && selection.dragged
    // True for the one monitor the drag pointer is currently on.
    readonly property bool hasCursor: selection.cursorX >= offsetX && selection.cursorX < offsetX + width && selection.cursorY >= offsetY && selection.cursorY < offsetY + height
    // Crosshair position on this monitor, from the shared global pointer
    readonly property real mouseX: selection.pointerX - offsetX
    readonly property real mouseY: selection.pointerY - offsetY
    property alias pressed: mouseArea.pressed
    // When true, a tiny click (under 5px, no drag) is ignored instead of
    // capturing the whole monitor (shell.qml: [region] clickCapture off, or
    // an action that would send the capture away).
    property bool requireDrag: false
    // Smallest dragged region in pixels ([region] minSize)
    property int minSize: 20
    // false: no crosshair (the built-in editor is drawing on the box)
    property bool showGuides: true
    // The built-in editor holds the box: the size label stays, above it, on
    // the monitor holding the box's centre
    property bool holdLabel: false
    readonly property bool holdsCentre: selectionX + selectionWidth / 2 >= 0 && selectionX + selectionWidth / 2 < width && selectionY + selectionHeight / 2 >= 0 && selectionY + selectionHeight / 2 < height
    // Room the held label takes above the box (0 when it isn't there)
    readonly property real labelSpace: holdLabel && dimLabel.visible && dimLabel.y < selectionY ? selectionY - dimLabel.y : 0

    // Local coordinates on this monitor (full-monitor fallback, or a drag
    // that stayed inside this monitor).
    signal regionSelected(real x, real y, real width, real height)
    // Global layout coordinates (drag that crossed onto other monitors).
    signal globalRegionSelected(real x, real y, real width, real height)

    function clearSelection() {
        root.selection.clear(root.offsetX, root.offsetY);
    }

    // A found area under the pointer (detection): cut out of the dim like a
    // selection, until a drag starts
    readonly property bool hoverShown: selection.hoverShown && !holdLabel

    // The box on show: the found area, else the selection
    readonly property vector4d shownRect: hoverShown ? Qt.vector4d(root.selection.hoverX - root.offsetX, root.selection.hoverY - root.offsetY, root.selection.hoverWidth, root.selection.hoverHeight) : Qt.vector4d(root.selectionX, root.selectionY, root.selectionWidth, root.selectionHeight)

    ShaderEffect {
        property vector4d selectionRect: root.shownRect
        property real dimOpacity: root.dimOpacity
        property vector2d screenSize: Qt.vector2d(root.width, root.height)
        property real borderRadius: root.borderRadius
        property real outlineThickness: root.outlineThickness

        anchors.fill: parent
        z: 0
        fragmentShader: root.fragmentShader
    }

    Item {
        id: guides
        anchors.fill: parent
        z: 2

        function requestPaint() {}

        readonly property color guideColor: Qt.rgba(1, 1, 1, 0.5)

        Shape {
            anchors.fill: parent
            visible: !root.dragging && root.showGuides

            ShapePath {
                strokeWidth: 1
                strokeColor: guides.guideColor
                strokeStyle: ShapePath.DashLine
                dashPattern: [4, 4]
                fillColor: "transparent"
                startX: root.mouseX; startY: 0
                PathLine { x: root.mouseX; y: guides.height }
            }
            ShapePath {
                strokeWidth: 1
                strokeColor: guides.guideColor
                strokeStyle: ShapePath.DashLine
                dashPattern: [4, 4]
                fillColor: "transparent"
                startX: 0; startY: root.mouseY
                PathLine { x: guides.width; y: root.mouseY }
            }
        }

        Shape {
            anchors.fill: parent
            visible: root.dragging

            ShapePath {
                strokeWidth: 1
                strokeColor: guides.guideColor
                strokeStyle: ShapePath.DashLine
                dashPattern: [4, 4]
                fillColor: "transparent"
                startX: root.selectionX; startY: 0
                PathLine { x: root.selectionX; y: guides.height }
            }
            ShapePath {
                strokeWidth: 1
                strokeColor: guides.guideColor
                strokeStyle: ShapePath.DashLine
                dashPattern: [4, 4]
                fillColor: "transparent"
                startX: root.selectionX + root.selectionWidth; startY: 0
                PathLine { x: root.selectionX + root.selectionWidth; y: guides.height }
            }
            ShapePath {
                strokeWidth: 1
                strokeColor: guides.guideColor
                strokeStyle: ShapePath.DashLine
                dashPattern: [4, 4]
                fillColor: "transparent"
                startX: 0; startY: root.selectionY
                PathLine { x: guides.width; y: root.selectionY }
            }
            ShapePath {
                strokeWidth: 1
                strokeColor: guides.guideColor
                strokeStyle: ShapePath.DashLine
                dashPattern: [4, 4]
                fillColor: "transparent"
                startX: 0; startY: root.selectionY + root.selectionHeight
                PathLine { x: guides.width; y: root.selectionY + root.selectionHeight }
            }
        }
    }

    MouseArea {
        id: mouseArea

        anchors.fill: parent
        z: 3
        hoverEnabled: true
        acceptedButtons: Qt.LeftButton | Qt.RightButton
        cursorShape: Qt.CrossCursor
        // While a button is held, the compositor keeps pointer focus on this
        // surface (Wayland implicit grab) and keeps sending motion with
        // surface-local coordinates that go past our bounds when the pointer
        // is over another monitor. Adding the monitor offset turns them into
        // global coordinates, so the drag can continue across monitors.
        onPressed: (mouse) => {
            const s = root.selection;
            if (mouse.button === Qt.RightButton) {
                s.canceled = true;
                root.clearSelection();
                return ;
            }
            s.begin(mouse.x + root.offsetX, mouse.y + root.offsetY, !!(mouse.modifiers & Qt.ControlModifier));
        }
        onPositionChanged: (mouse) => {
            root.selection.pointerX = mouse.x + root.offsetX;
            root.selection.pointerY = mouse.y + root.offsetY;
            const s = root.selection;
            if (s.selecting && !s.canceled && (mouse.buttons & Qt.LeftButton))
                s.update(mouse.x + root.offsetX, mouse.y + root.offsetY, !!(mouse.modifiers & Qt.ControlModifier));

        }
        onReleased: (mouse) => {
            const s = root.selection;
            if (mouse.button === Qt.RightButton || s.canceled) {
                if (mouse.buttons === 0)
                    s.canceled = false;

                root.clearSelection();
                return ;
            }
            root.finishDrag();
        }
        // Detection: the wheel steps out to the area round the outlined one
        // (up) and back in (down); a touchpad's small steps add up
        property real wheelSum: 0
        onWheel: (wheel) => {
            if (!root.selection.hoverOn) {
                wheel.accepted = false;
                return ;
            }
            wheelSum += wheel.angleDelta.y;
            while (Math.abs(wheelSum) >= 120) {
                root.selection.stepHover(wheelSum > 0 ? 1 : -1);
                wheelSum -= wheelSum > 0 ? 120 : -120;
            }
        }
    }

    // A left-button drag ended: capture what it picked (or nothing). Also
    // called by the built-in editor, which runs a drag outside its area
    // itself (shell.qml).
    function finishDrag() {
        const s = root.selection;
        if (s.dragWidth < 5 && s.dragHeight < 5 && s.pressHover) {
            // A click on an outlined area (detection) takes it
            const a = s.pressHover;
            s.pressHover = null;
            const lx = a.x - root.offsetX, ly = a.y - root.offsetY;
            if (lx >= 0 && ly >= 0 && lx + a.w <= root.width && ly + a.h <= root.height)
                root.regionSelected(Math.round(lx), Math.round(ly), Math.round(a.w), Math.round(a.h));
            else
                root.globalRegionSelected(Math.round(a.x), Math.round(a.y), Math.round(a.w), Math.round(a.h));
        } else if (s.dragWidth < 5 && s.dragHeight < 5) {
            // A click without a real drag captures the whole monitor,
            // unless a drag is required (the capture would be uploaded).
            // With a ratio: the biggest box of it, centred.
            if (root.requireDrag) {
                root.clearSelection();
                return ;
            }
            const f = s.fit(root.width, root.height);
            root.regionSelected(Math.round((root.width - f[0]) / 2), Math.round((root.height - f[1]) / 2), Math.round(f[0]), Math.round(f[1]));
        } else if (s.targetWidth < Math.max(1, root.minSize) || s.targetHeight < Math.max(1, root.minSize)) {
            // Too small (a shaky click, or dragged along one edge with a
            // ratio on): below [region] minSize, so capture nothing
            root.clearSelection();
            return ;
        } else {
            const lx = s.targetX - root.offsetX;
            const ly = s.targetY - root.offsetY;
            if (lx >= 0 && ly >= 0 && lx + s.targetWidth <= root.width && ly + s.targetHeight <= root.height)
                root.regionSelected(Math.round(lx), Math.round(ly), Math.round(s.targetWidth), Math.round(s.targetHeight));
            else
                root.globalRegionSelected(Math.round(s.targetX), Math.round(s.targetY), Math.round(s.targetWidth), Math.round(s.targetHeight));
        }
        s.selecting = false;
    }

    Rectangle {
        id: dimLabel

        // Only the monitor the pointer is on shows the size label, and only
        // once the box is big enough to be captured (same limit as minSize).
        visible: root.holdLabel ? root.holdsCentre && root.selectionWidth > 0 : root.dragging && !root.canceled && root.selectionWidth >= Math.max(1, root.minSize) && root.selectionHeight >= Math.max(1, root.minSize) && root.hasCursor
        z: 4
        x: Math.max(10, Math.min(root.width - width - 10, root.selectionX + root.selectionWidth / 2 - width / 2))
        y: {
            const labelHeight = height;
            if (root.selectionY - labelHeight - 10 > 10)
                return root.selectionY - labelHeight - 10;

            // Held: below the box is the editor's toolbar
            if (!root.holdLabel && root.selectionY + root.selectionHeight + labelHeight + 10 < root.height - 10)
                return root.selectionY + root.selectionHeight + 10;

            // Fallback to inside top if no space above or below; keep it on
            // this monitor when the selection's top is on another one.
            return Math.max(10, Math.min(root.height - labelHeight - 10, root.selectionY + 10));
        }
        width: labelText.implicitWidth + 24
        height: labelText.implicitHeight + 12
        radius: height / 2
        color: Qt.rgba(0.08, 0.08, 0.1, 0.82)
        border.width: 1
        border.color: Qt.rgba(1, 1, 1, 0.18)

        // Text in labelColor (the × dimmer); with labelGradient a shader
        // slides labelColor and accent bands across the glyphs.
        Text {
            id: labelText

            anchors.centerIn: parent
            textFormat: Text.StyledText
            // × in labelColor at 44% opacity (StyledText reads #AARRGGBB)
            readonly property string dimHex: "#70" + [root.labelColor.r, root.labelColor.g, root.labelColor.b].map(v => Math.round(v * 255).toString(16).padStart(2, "0")).join("")

            text: `${Math.round(root.selectionWidth)} <font color="${dimHex}">×</font> ${Math.round(root.selectionHeight)}`
            color: root.labelColor
            font.pixelSize: 14
            font.weight: Font.Medium
            font.family: "monospace"
            layer.enabled: root.labelGradient

            layer.effect: ShaderEffect {
                property color base: root.labelColor
                property color accent: root.labelAccent
                property real phase: 0

                fragmentShader: Qt.resolvedUrl("../shaders/textgradient.frag.qsb")

                NumberAnimation on phase {
                    running: dimLabel.visible && root.labelGradient
                    loops: Animation.Infinite
                    from: 0
                    to: 1
                    duration: Math.max(100, Math.round(2400 / root.labelGradientSpeed))
                }

            }

        }

    }

}
