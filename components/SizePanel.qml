/*
 * Copyright (c) 2026 gravesxe
 *
 * This source code is licensed under the MIT license found in the
 * LICENSE file in the root directory of this source tree.
 */

// The built-in editor's size panel: a slider with - and + for the picked
// size (line width, font size, marker diameter, ...) in whole pixels.

import QtQuick

Rectangle {
    id: panel

    property real value: 4
    property real from: 1
    property real to: 40
    property var theme: null

    // newStep: a new undo step (false while the same drag goes on)
    signal picked(real size, bool newStep)

    readonly property real shown: Math.max(from, Math.min(to, Math.round(value)))

    function pick(v, newStep) {
        const n = Math.max(from, Math.min(to, Math.round(v)));
        if (n !== shown)
            picked(n, newStep);
    }

    width: 260
    height: 44
    radius: height / 2
    color: theme ? theme.barBackground : Qt.rgba(0.05, 0.07, 0.09, 0.9)
    border.color: theme ? theme.barBorder : "transparent"
    border.width: 1

    // Presses here never reach the editor beneath; the wheel steps by 1
    MouseArea {
        anchors.fill: parent
        acceptedButtons: Qt.AllButtons
        onPressed: (mouse) => mouse.accepted = true
        onWheel: (wheel) => panel.pick(panel.shown + (wheel.angleDelta.y > 0 ? 1 : -1), true)
    }

    Row {
        anchors.centerIn: parent
        spacing: 8

        StepButton {
            label: "−"
            enabled: panel.shown > panel.from
            onClicked: panel.pick(panel.shown - 1, true)
        }

        Item {
            id: track

            width: 140
            height: 28
            anchors.verticalCenter: parent.verticalCenter

            readonly property real frac: (panel.shown - panel.from) / Math.max(1, panel.to - panel.from)

            Rectangle {
                anchors.verticalCenter: parent.verticalCenter
                width: parent.width
                height: 4
                radius: 2
                color: Qt.rgba(1, 1, 1, 0.18)
            }

            Rectangle {
                anchors.verticalCenter: parent.verticalCenter
                width: knob.x + knob.width / 2
                height: 4
                radius: 2
                color: panel.theme ? panel.theme.accent : "white"
            }

            Rectangle {
                id: knob

                width: 16
                height: 16
                radius: 8
                anchors.verticalCenter: parent.verticalCenter
                x: track.frac * (track.width - width)
                color: panel.theme ? panel.theme.accent : "white"
                border.color: "white"
                border.width: 2
            }

            MouseArea {
                function set(mouse, newStep) {
                    const f = Math.max(0, Math.min(1, (mouse.x - knob.width / 2) / (track.width - knob.width)));
                    panel.pick(panel.from + f * (panel.to - panel.from), newStep);
                }

                anchors.fill: parent
                preventStealing: true
                cursorShape: Qt.PointingHandCursor
                // One undo step per drag: the first change makes it
                property bool stepped: false
                onPressed: (mouse) => {
                    stepped = false;
                    const before = panel.shown;
                    set(mouse, true);
                    stepped = panel.shown !== before;
                }
                onPositionChanged: (mouse) => {
                    const before = panel.shown;
                    set(mouse, !stepped);
                    if (panel.shown !== before)
                        stepped = true;
                }
            }
        }

        StepButton {
            label: "+"
            enabled: panel.shown < panel.to
            onClicked: panel.pick(panel.shown + 1, true)
        }

        Text {
            anchors.verticalCenter: parent.verticalCenter
            width: 40
            text: panel.shown + " px"
            color: panel.theme ? panel.theme.barText : "white"
            font.pixelSize: 12
            font.weight: Font.DemiBold
        }
    }

    component StepButton: Rectangle {
        id: btn

        property string label: ""

        signal clicked()

        width: 24
        height: 24
        radius: 12
        anchors.verticalCenter: parent ? parent.verticalCenter : undefined
        opacity: enabled ? 1 : 0.4
        color: btnMa.containsMouse ? Qt.rgba(1, 1, 1, 0.12) : Qt.rgba(1, 1, 1, 0.05)

        Text {
            anchors.centerIn: parent
            text: btn.label
            color: panel.theme ? panel.theme.barText : "white"
            font.pixelSize: 15
            font.weight: Font.DemiBold
        }

        MouseArea {
            id: btnMa

            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: btn.clicked()
        }
    }
}
