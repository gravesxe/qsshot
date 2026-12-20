/*
 * Copyright (c) 2026 gravesxe
 *
 * This source code is licensed under the MIT license found in the
 * LICENSE file in the root directory of this source tree.
 */

// The built-in editor's colour panel: the palette ([edit] palette), a
// saturation/brightness square, hue and opacity sliders and a hex code.
// Colours go in and out as "#rrggbbaa" (alpha last, like qss-edit).

import QtQuick

Rectangle {
    id: panel

    // The colour shown, "#rrggbb" or "#rrggbbaa"
    property string value: "#ff3b30ff"
    property var swatches: []
    property var theme: null

    // newStep: a new undo step (false while the same drag goes on)
    signal picked(string hex, bool newStep)
    // Enter in the hex field: done with the panel
    signal accepted()

    // Current colour as HSV + alpha (hue kept when the colour is grey)
    property real hue: 0
    property real sat: 1
    property real val: 1
    property real alpha: 1
    property bool dragging: false
    readonly property string valueHex: parse(value) ? hex(parse(value)) : ""

    function parse(h) {
        const m = String(h).match(/^#?([0-9a-f]{3}|[0-9a-f]{6}|[0-9a-f]{8})$/i);
        if (!m)
            return null;
        let d = m[1];
        if (d.length === 3)
            d = d.split("").map((x) => x + x).join("");
        const n = (i) => parseInt(d.substr(i, 2), 16) / 255;
        return Qt.rgba(n(0), n(2), n(4), d.length === 8 ? n(6) : 1);
    }

    function hex(c) {
        return "#" + [c.r, c.g, c.b, c.a].map((v) => Math.round(v * 255).toString(16).padStart(2, "0")).join("");
    }

    // "#rrggbb", or "#rrggbbaa" when not opaque
    function shortHex(h) {
        const s = String(h).toLowerCase();
        return s.length === 9 && s.endsWith("ff") ? s.substr(0, 7) : s;
    }

    function syncFrom(h) {
        const c = parse(h);
        if (!c)
            return ;
        if (c.hsvHue >= 0)
            hue = c.hsvHue;
        sat = c.hsvSaturation;
        val = c.hsvValue;
        alpha = c.a;
        if (!hexField.activeFocus)
            hexField.text = shortHex(h);
    }

    function emitHsv(newStep) {
        picked(hex(Qt.hsva(hue, sat, val, alpha)), newStep);
    }

    // A hidden item keeps keyboard focus in Qt: let go of it, or the hidden
    // hex field would swallow the editor's keys
    onVisibleChanged: {
        if (!visible)
            hexField.focus = false;
    }
    onValueChanged: {
        if (!dragging)
            syncFrom(value);
    }
    Component.onCompleted: syncFrom(value)

    width: 224
    height: content.implicitHeight + 24
    radius: 18
    color: theme ? theme.barBackground : Qt.rgba(0.05, 0.07, 0.09, 0.9)
    border.color: theme ? theme.barBorder : "transparent"
    border.width: 1

    // Presses here never reach the editor beneath
    MouseArea {
        anchors.fill: parent
        acceptedButtons: Qt.AllButtons
        onPressed: (mouse) => mouse.accepted = true
    }

    Column {
        id: content

        x: 12
        y: 12
        width: parent.width - 24
        spacing: 10

        Flow {
            width: parent.width
            spacing: 6

            Repeater {
                model: panel.swatches

                delegate: Rectangle {
                    required property string modelData
                    readonly property color c: panel.parse(modelData) || "transparent"
                    readonly property bool current: panel.parse(modelData) !== null && panel.hex(c) === panel.valueHex

                    width: 22
                    height: 22
                    radius: 11
                    color: c
                    border.width: current ? 2 : 1
                    border.color: current ? (panel.theme ? panel.theme.accent : "white") : Qt.rgba(1, 1, 1, 0.25)

                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: panel.picked(panel.hex(parent.c), true)
                    }

                }

            }

        }

        // Saturation (left to right) and brightness (top to bottom)
        Rectangle {
            id: svBox

            width: parent.width
            height: 120
            radius: 10
            color: Qt.hsva(panel.hue, 1, 1, 1)

            Rectangle {
                anchors.fill: parent
                radius: parent.radius

                gradient: Gradient {
                    orientation: Gradient.Horizontal

                    GradientStop {
                        position: 0
                        color: "white"
                    }

                    GradientStop {
                        position: 1
                        color: "transparent"
                    }

                }

            }

            Rectangle {
                anchors.fill: parent
                radius: parent.radius

                gradient: Gradient {
                    GradientStop {
                        position: 0
                        color: "transparent"
                    }

                    GradientStop {
                        position: 1
                        color: "black"
                    }

                }

            }

            Rectangle {
                x: panel.sat * (svBox.width - 1) - width / 2
                y: (1 - panel.val) * (svBox.height - 1) - height / 2
                width: 14
                height: 14
                radius: 7
                color: Qt.hsva(panel.hue, panel.sat, panel.val, 1)
                border.color: "white"
                border.width: 2
            }

            MouseArea {
                function set(mouse, newStep) {
                    panel.sat = Math.max(0, Math.min(1, mouse.x / (svBox.width - 1)));
                    panel.val = 1 - Math.max(0, Math.min(1, mouse.y / (svBox.height - 1)));
                    panel.emitHsv(newStep);
                }

                anchors.fill: parent
                preventStealing: true
                cursorShape: Qt.CrossCursor
                onPressed: (mouse) => {
                    panel.dragging = true;
                    set(mouse, true);
                }
                onPositionChanged: (mouse) => set(mouse, false)
                onReleased: panel.dragging = false
                onCanceled: panel.dragging = false
            }

        }

        // Hue and opacity sliders
        Repeater {
            model: ["hue", "alpha"]

            delegate: Rectangle {
                id: slider

                required property string modelData
                readonly property bool isHue: modelData === "hue"

                width: content.width
                height: 14
                radius: 7
                color: isHue ? "transparent" : "#3a3a3a"
                border.color: Qt.rgba(1, 1, 1, 0.2)
                border.width: 1

                Rectangle {
                    anchors.fill: parent
                    radius: parent.radius
                    visible: slider.isHue

                    gradient: Gradient {
                        orientation: Gradient.Horizontal

                        GradientStop {
                            position: 0
                            color: "#ff0000"
                        }

                        GradientStop {
                            position: 1 / 6
                            color: "#ffff00"
                        }

                        GradientStop {
                            position: 2 / 6
                            color: "#00ff00"
                        }

                        GradientStop {
                            position: 3 / 6
                            color: "#00ffff"
                        }

                        GradientStop {
                            position: 4 / 6
                            color: "#0000ff"
                        }

                        GradientStop {
                            position: 5 / 6
                            color: "#ff00ff"
                        }

                        GradientStop {
                            position: 1
                            color: "#ff0000"
                        }

                    }

                }

                Rectangle {
                    anchors.fill: parent
                    radius: parent.radius
                    visible: !slider.isHue

                    gradient: Gradient {
                        orientation: Gradient.Horizontal

                        GradientStop {
                            position: 0
                            color: "transparent"
                        }

                        GradientStop {
                            position: 1
                            color: Qt.hsva(panel.hue, panel.sat, panel.val, 1)
                        }

                    }

                }

                Rectangle {
                    x: (slider.isHue ? panel.hue : panel.alpha) * (slider.width - 1) - width / 2
                    anchors.verticalCenter: parent.verticalCenter
                    width: 18
                    height: 18
                    radius: 9
                    color: slider.isHue ? Qt.hsva(panel.hue, 1, 1, 1) : Qt.hsva(panel.hue, panel.sat, panel.val, panel.alpha)
                    border.color: "white"
                    border.width: 2
                }

                MouseArea {
                    function set(mouse, newStep) {
                        const f = Math.max(0, Math.min(1, mouse.x / (slider.width - 1)));
                        if (slider.isHue)
                            panel.hue = Math.min(f, 0.9999);
                        else
                            panel.alpha = f;
                        panel.emitHsv(newStep);
                    }

                    anchors.fill: parent
                    anchors.margins: -4
                    preventStealing: true
                    cursorShape: Qt.PointingHandCursor
                    onPressed: (mouse) => {
                        panel.dragging = true;
                        set(mouse, true);
                    }
                    onPositionChanged: (mouse) => set(mouse, false)
                    onReleased: panel.dragging = false
                    onCanceled: panel.dragging = false
                }

            }

        }

        // Preview and hex code
        Row {
            spacing: 8

            Rectangle {
                width: 30
                height: 30
                radius: 15
                color: panel.parse(panel.value) || "transparent"
                border.color: Qt.rgba(1, 1, 1, 0.25)
                border.width: 1
            }

            Rectangle {
                width: content.width - 38
                height: 30
                radius: 15
                color: Qt.rgba(1, 1, 1, hexField.activeFocus ? 0.12 : 0.06)
                border.color: hexField.activeFocus && panel.theme ? panel.theme.accent : "transparent"
                border.width: 1

                TextInput {
                    id: hexField

                    // Typing a full code (6 or 8 digits) applies it at once;
                    // only the first one makes an undo step
                    property bool typed: false

                    anchors.fill: parent
                    anchors.leftMargin: 12
                    anchors.rightMargin: 12
                    verticalAlignment: TextInput.AlignVCenter
                    color: panel.theme ? panel.theme.barText : "white"
                    selectionColor: panel.theme ? panel.theme.accent : "#3070ff"
                    selectedTextColor: panel.theme ? panel.theme.accentText : "white"
                    font.pixelSize: 13
                    font.family: "monospace"
                    selectByMouse: true
                    maximumLength: 9
                    validator: RegularExpressionValidator {
                        regularExpression: /#?[0-9a-fA-F]{0,8}/
                    }
                    onActiveFocusChanged: {
                        typed = false;
                        if (!activeFocus)
                            text = panel.shortHex(panel.value);
                    }
                    onTextEdited: {
                        const digits = text.replace("#", "");
                        if (digits.length !== 6 && digits.length !== 8)
                            return ;
                        panel.picked(panel.hex(panel.parse(digits)), !typed);
                        typed = true;
                    }
                    onAccepted: {
                        const c = panel.parse(text);
                        if (c && !typed)
                            panel.picked(panel.hex(c), true);
                        panel.accepted();
                    }

                    MouseArea {
                        // The window may not have keyboard focus yet
                        anchors.fill: parent
                        cursorShape: Qt.IBeamCursor
                        onPressed: (mouse) => {
                            hexField.forceActiveFocus();
                            mouse.accepted = false;
                        }
                    }

                }

            }

        }

    }

}
