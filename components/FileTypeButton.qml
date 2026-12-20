/*
 * Copyright (c) 2026 gravesxe
 *
 * This source code is licensed under the MIT license found in the
 * LICENSE file in the root directory of this source tree.
 */

// Small pill above the bar: a name and its current value ("File type  JPG").
// Used for the file type (click opens the picker) and the clipboard
// content (click switches image/path). Both apply to this screenshot only.

import QtQuick

Rectangle {
    id: root

    property var theme: null
    property string title: "Type"
    property string label: ""
    property string tipKey: "F"
    property string tipSide: "above"
    property string tipDescription: "The file type for this screenshot, saved and copied. Click to change it. The default comes from config.toml."

    signal clicked()

    width: row.implicitWidth + 28
    height: 32
    radius: height / 2
    color: theme ? theme.barBackground : "transparent"
    border.color: mouse.containsMouse && theme ? theme.accent : (theme ? theme.barBorder : "transparent")
    border.width: 1

    Row {
        id: row

        anchors.centerIn: parent
        spacing: 8

        Text {
            anchors.verticalCenter: parent.verticalCenter
            text: root.title
            color: root.theme ? root.theme.barText : "white"
            font.pixelSize: 13
            font.weight: Font.Medium
        }

        Text {
            anchors.verticalCenter: parent.verticalCenter
            text: root.label
            color: root.theme ? root.theme.accent : "white"
            font.pixelSize: 13
            font.weight: Font.Bold
        }

    }

    MouseArea {
        id: mouse

        anchors.fill: parent
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        onClicked: {
            tip.dismiss();
            root.clicked();
        }
    }

    HoverTip {
        id: tip

        theme: root.theme
        title: root.title
        key: root.tipKey
        description: root.tipDescription
        side: root.tipSide
        hovering: mouse.containsMouse
    }

    Behavior on border.color {
        enabled: root.theme ? root.theme.animations : false

        ColorAnimation {
            duration: 150
        }

    }

}
