/*
 * Copyright (c) 2026 gravesxe
 *
 * This source code is licensed under the MIT license found in the
 * LICENSE file in the root directory of this source tree.
 */

// File type picker: opened from the Type button (or F), and before each
// capture when [save] format = "ask". A full-screen layer
// that eats clicks (so the selection underneath can't change) with a grid of
// common formats in the middle. Also used for the aspect ratio picker
// (Ratio button or shift + R), with ratios as the "formats". Every format ImageMagick can write still works
// from config.toml or --format; this grid only holds the common ones.
//
// Keyboard (arrows, Enter, Escape) is handled by Shortcuts in shell.qml:
// keyboard focus may sit on another monitor's overlay than the one showing
// the picker. The highlighted index lives in shell.qml for the same reason.
// Formats the local ImageMagick cannot write are greyed out.

import QtQuick

Item {
    id: root

    property var theme: null
    // Upper-case coder names, as ImageMagick lists them.
    property var formats: []
    // Formats ImageMagick can write. Empty = unknown (probe failed): allow all.
    property var writable: []
    property int index: 0
    property int columns: 5
    property string title: "File type for this screenshot"
    property string hint: "Enter to choose · Esc or right-click to close · default and more types in config.toml"

    signal hovered(int index)
    signal chosen(int index)
    signal cancelled()

    function canWrite(f) {
        return writable.length === 0 || writable.indexOf(f) !== -1;
    }

    // Swallow every click outside the card: the selection stays as it is.
    MouseArea {
        anchors.fill: parent
        acceptedButtons: Qt.AllButtons
        onClicked: (mouse) => {
            if (mouse.button === Qt.RightButton)
                root.cancelled();

        }
        onWheel: (wheel) => {
            wheel.accepted = true;
        }
    }

    Rectangle {
        id: card

        readonly property real cell: 76
        readonly property real gap: 8

        anchors.centerIn: parent
        width: Math.max(grid.width, hint.implicitWidth) + 48
        height: header.height + grid.height + hint.height + 56
        radius: 20
        color: root.theme ? root.theme.barBackground : "#cc0d1117"
        border.color: root.theme ? root.theme.barBorder : "transparent"
        border.width: 1
        scale: root.visible ? 1 : 0.96
        opacity: root.visible ? 1 : 0

        Text {
            id: header

            anchors.top: parent.top
            anchors.topMargin: 18
            anchors.horizontalCenter: parent.horizontalCenter
            text: root.title
            color: root.theme ? root.theme.barText : "white"
            font.pixelSize: 17
            font.weight: Font.Bold
        }

        Grid {
            id: grid

            anchors.top: header.bottom
            anchors.topMargin: 14
            anchors.horizontalCenter: parent.horizontalCenter
            columns: root.columns
            spacing: card.gap

            Repeater {
                model: root.formats

                Rectangle {
                    id: chip

                    required property string modelData
                    required property int index
                    readonly property bool enabled_: root.canWrite(modelData)
                    readonly property bool selected: root.index === index

                    width: card.cell
                    height: 40
                    radius: height / 2
                    opacity: enabled_ ? 1 : 0.35
                    color: {
                        if (!root.theme)
                            return "transparent";

                        if (selected)
                            return root.theme.accent;

                        if (chipMouse.containsMouse && enabled_)
                            return Qt.rgba(root.theme.accent.r, root.theme.accent.g, root.theme.accent.b, 0.2);

                        return "transparent";
                    }
                    border.color: root.theme ? root.theme.barBorder : "transparent"
                    border.width: selected ? 0 : 1

                    Text {
                        anchors.centerIn: parent
                        text: chip.modelData === "JPEG" ? "JPG" : chip.modelData
                        color: chip.selected ? (root.theme ? root.theme.accentText : "black") : (root.theme ? root.theme.barText : "white")
                        font.pixelSize: 14
                        font.weight: chip.selected ? Font.Bold : Font.Medium
                    }

                    MouseArea {
                        id: chipMouse

                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: chip.enabled_ ? Qt.PointingHandCursor : Qt.ArrowCursor
                        onEntered: {
                            if (chip.enabled_)
                                root.hovered(chip.index);

                        }
                        onClicked: {
                            if (chip.enabled_)
                                root.chosen(chip.index);

                        }
                    }

                    Behavior on color {
                        enabled: root.theme ? root.theme.animations : false

                        ColorAnimation {
                            duration: 120
                        }

                    }

                }

            }

        }

        Text {
            id: hint

            anchors.top: grid.bottom
            anchors.topMargin: 14
            anchors.horizontalCenter: parent.horizontalCenter
            text: root.hint
            color: root.theme ? root.theme.barText : "white"
            opacity: 0.7
            font.pixelSize: 12
        }

        Behavior on scale {
            enabled: root.theme ? root.theme.animations : false

            NumberAnimation {
                duration: 160
                easing.type: Easing.OutCubic
            }

        }

    }

}
