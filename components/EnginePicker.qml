/*
 * Copyright (c) 2026 gravesxe
 *
 * This source code is licensed under the MIT license found in the
 * LICENSE file in the root directory of this source tree.
 */

// Image search engine picker: opened from the Search button (or shift + L).
// Tick any number of engines; row 0 ticks them all. Like FormatPicker it is a
// full-screen layer that eats clicks, and the keyboard (arrows, Tab, Space,
// Enter, Escape) is handled by Shortcuts in shell.qml, which also keeps the
// highlighted row and the ticked list: keyboard focus may sit on another
// monitor's overlay than the one showing the picker.

import QtQuick

Item {
    id: root

    property var theme: null
    // [{ id, name, note }], as searchEngineList in shell.qml
    property var engines: []
    // Ticked engine ids
    property var selected: []
    // Highlighted row: 0 = All, 1.. = engines
    property int index: 0
    property string title: "Image search engines"
    // Upload is on: engines that can search by the uploaded link say so
    property bool byLink: false

    signal hovered(int index)
    signal toggled(int index)
    signal done()
    signal cancelled()

    readonly property bool allOn: engines.length > 0 && selected.length === engines.length
    readonly property color textColor: theme ? theme.barText : "white"
    readonly property color accent: theme ? theme.accent : "#88c0d0"
    readonly property color accentText: theme ? theme.accentText : "black"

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

        anchors.centerIn: parent
        width: Math.max(list.width, hint.implicitWidth, header.implicitWidth) + 48
        height: header.height + list.height + doneButton.height + hint.height + 70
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
            color: root.textColor
            font.pixelSize: 17
            font.weight: Font.Bold
        }

        Column {
            id: list

            readonly property real rowWidth: 360

            anchors.top: header.bottom
            anchors.topMargin: 14
            anchors.horizontalCenter: parent.horizontalCenter
            spacing: 4

            Repeater {
                // Row 0 is "All", then one row per engine
                model: [{
                    "id": "",
                    "name": "All engines",
                    "note": ""
                }].concat(root.engines)

                Rectangle {
                    id: row

                    required property var modelData
                    required property int index
                    readonly property bool ticked: index === 0 ? root.allOn : root.selected.indexOf(modelData.id) !== -1
                    readonly property bool highlighted: root.index === index

                    width: list.rowWidth
                    height: 36
                    radius: height / 2
                    color: {
                        if (highlighted)
                            return Qt.rgba(root.accent.r, root.accent.g, root.accent.b, 0.3);

                        if (rowMouse.containsMouse)
                            return Qt.rgba(root.accent.r, root.accent.g, root.accent.b, 0.15);

                        return "transparent";
                    }
                    border.color: highlighted ? root.accent : "transparent"
                    border.width: 1

                    // Tick box
                    Rectangle {
                        id: box

                        anchors.left: parent.left
                        anchors.leftMargin: 12
                        anchors.verticalCenter: parent.verticalCenter
                        width: 18
                        height: 18
                        radius: 5
                        color: row.ticked ? root.accent : "transparent"
                        border.color: row.ticked ? root.accent : root.textColor
                        border.width: row.ticked ? 0 : 1.5
                        opacity: row.ticked ? 1 : 0.7

                        Text {
                            anchors.centerIn: parent
                            text: "✓"
                            visible: row.ticked
                            color: root.accentText
                            font.pixelSize: 13
                            font.weight: Font.Bold
                        }

                    }

                    Text {
                        anchors.left: box.right
                        anchors.leftMargin: 10
                        anchors.verticalCenter: parent.verticalCenter
                        text: row.modelData.name
                        color: root.textColor
                        font.pixelSize: 14
                        font.weight: row.index === 0 ? Font.Bold : Font.Medium
                    }

                    // What to do on that page
                    Text {
                        anchors.right: parent.right
                        anchors.rightMargin: 14
                        anchors.verticalCenter: parent.verticalCenter
                        text: root.byLink && row.modelData.byUrl ? "by link, no paste" : row.modelData.note
                        color: root.textColor
                        opacity: 0.6
                        font.pixelSize: 12
                    }

                    MouseArea {
                        id: rowMouse

                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onEntered: root.hovered(row.index)
                        onClicked: root.toggled(row.index)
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

        Rectangle {
            id: doneButton

            anchors.top: list.bottom
            anchors.topMargin: 14
            anchors.horizontalCenter: parent.horizontalCenter
            width: doneText.implicitWidth + 40
            height: 36
            radius: height / 2
            color: doneMouse.containsMouse ? Qt.lighter(root.accent, 1.15) : root.accent

            Text {
                id: doneText

                anchors.centerIn: parent
                text: root.selected.length === 1 ? "Search with 1 engine" : "Search with " + root.selected.length + " engines"
                color: root.accentText
                font.pixelSize: 14
                font.weight: Font.Bold
            }

            MouseArea {
                id: doneMouse

                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: root.done()
            }

        }

        Text {
            id: hint

            anchors.top: doneButton.bottom
            anchors.topMargin: 12
            anchors.horizontalCenter: parent.horizontalCenter
            text: "Space or click to tick · Enter to confirm · Esc or right-click to close · defaults in config.toml"
            color: root.textColor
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
