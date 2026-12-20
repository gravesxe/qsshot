/*
 * Copyright (c) 2026 Ronin-CK
 *
 * This source code is licensed under the MIT license found in the
 * LICENSE file in the root directory of this source tree.
 */

import QtQuick
import QtQuick.Window

// Delayed, two-stage tooltip for icon-only controls (Material 3 style):
//   after nameDelay   -> small pill with the name (+ key chip)
//   after detailDelay -> grows into a rounded card with a short description
// Sits centred above its parent (or below, left or right: `side`). Drive it
// with `hovering`.
Item {
    id: root

    property var theme: null
    property string title: ""
    property string description: ""
    property string key: ""
    property bool hovering: false
    property int nameDelay: 1000
    property int detailDelay: 2000
    // After the pointer leaves, wait this long before hiding
    property int hideDelay: 300
    property real gap: 10
    // "above" (default), "below", "left" or "right" of the parent
    property string side: "above"
    readonly property bool sideways: side === "left" || side === "right"
    property real maxDescriptionWidth: 260
    // 0 = hidden, 1 = name, 2 = name + description
    property int stage: 0

    readonly property real pad: 12
    readonly property bool expanded: stage === 2 && description !== ""
    // Card layout stays on until the fade-out ends, so it doesn't shrink while hiding
    property bool cardShown: false
    // Where the tooltip is anchored, in window coordinates (for edge clamping)
    property real anchorX: 0
    property real windowWidth: 0
    property real anchorY: 0
    property real windowHeight: 0
    readonly property real edgeMargin: 8
    readonly property real titleRowWidth: titleRow.implicitWidth
    readonly property real descriptionWidth: Math.min(descMetrics.advanceWidth + 1, maxDescriptionWidth)
    // Bar text is semi-transparent (made for the see-through bar); on the
    // near-opaque tooltip use it at full strength (title) and 80% (description).
    readonly property color titleColor: {
        const c = theme ? theme.barText : Qt.rgba(1, 1, 1, 1);
        return Qt.rgba(c.r, c.g, c.b, 1);
    }
    readonly property color descriptionColor: Qt.rgba(titleColor.r, titleColor.g, titleColor.b, 0.8)
    readonly property color surface: {
        // Tooltips sit over arbitrary screenshots: keep the bar colour but
        // make it nearly opaque so the text stays readable.
        const c = theme ? theme.barBackground : Qt.rgba(0.15, 0.15, 0.15, 1);
        return Qt.rgba(c.r, c.g, c.b, Math.max(c.a, 0.92));
    }

    // Hide at once (e.g. the control was clicked)
    function dismiss() {
        nameTimer.stop();
        detailTimer.stop();
        hideTimer.stop();
        stage = 0;
    }

    function updateAnchor() {
        const p = root.mapToItem(null, 0, 0);
        anchorX = p.x;
        anchorY = p.y;
        windowWidth = root.Window.width;
        windowHeight = root.Window.height;
    }

    onStageChanged: {
        if (stage > 0)
            updateAnchor();

        if (stage === 2)
            cardShown = true;

    }
    onHoveringChanged: {
        if (hovering) {
            // Back within hideDelay: keep what is showing, and still grow later
            if (hideTimer.running) {
                hideTimer.stop();
                if (stage < 2)
                    detailTimer.restart();

                return ;
            }
            nameTimer.restart();
            detailTimer.restart();
        } else {
            nameTimer.stop();
            detailTimer.stop();
            if (stage > 0)
                hideTimer.restart();

        }
    }

    anchors.horizontalCenter: parent && !sideways ? parent.horizontalCenter : undefined
    anchors.verticalCenter: parent && sideways ? parent.verticalCenter : undefined
    anchors.bottom: parent && side === "above" ? parent.top : undefined
    anchors.top: parent && side === "below" ? parent.bottom : undefined
    anchors.right: parent && side === "left" ? parent.left : undefined
    anchors.left: parent && side === "right" ? parent.right : undefined
    width: 0
    height: 0
    z: 1000

    Timer {
        id: nameTimer

        interval: root.nameDelay
        onTriggered: root.stage = Math.max(root.stage, 1)
    }

    Timer {
        id: hideTimer

        interval: root.hideDelay
        onTriggered: root.stage = 0
    }

    Timer {
        id: detailTimer

        interval: root.detailDelay
        onTriggered: root.stage = 2
    }

    TextMetrics {
        id: descMetrics

        text: root.description
        font: descText.font
    }

    Rectangle {
        id: bubble

        readonly property bool card: root.cardShown && root.description !== ""

        width: (card ? Math.max(root.titleRowWidth, root.descriptionWidth) : root.titleRowWidth) + root.pad * 2
        height: card ? root.pad + titleRow.height + 6 + descText.implicitHeight + root.pad : 30
        // Bottom edge stays put, so the card grows upward; only the small lift animates
        property real lift: root.stage > 0 ? 4 : 0

        // Centred above the control, but kept on screen near the edges
        x: {
            if (root.side === "left")
                return -width - root.gap - lift;
            if (root.side === "right")
                return root.gap + lift;
            const half = width / 2;
            if (root.windowWidth <= 0)
                return -half;

            const left = Math.max(root.edgeMargin, Math.min(root.anchorX - half, root.windowWidth - root.edgeMargin - width));
            return left - root.anchorX;
        }
        onOpacityChanged: {
            if (opacity === 0)
                root.cardShown = false;

        }
        // Above: the bottom edge stays put, so the card grows upward.
        // Below: grows downward. Sideways: centred, kept on screen.
        y: {
            if (root.side === "above")
                return -height - root.gap - lift;
            if (root.side === "below")
                return root.gap + lift;
            const half = height / 2;
            if (root.windowHeight <= 0)
                return -half;
            const top = Math.max(root.edgeMargin, Math.min(root.anchorY - half, root.windowHeight - root.edgeMargin - height));
            return top - root.anchorY;
        }
        // Pill when small, rounded card when expanded (M3 plain -> rich tooltip)
        radius: bubble.card ? 14 : height / 2
        color: root.surface
        border.color: root.theme ? root.theme.barBorder : "transparent"
        border.width: 1
        opacity: root.stage > 0 ? 1 : 0
        visible: opacity > 0
        clip: true

        Row {
            id: titleRow

            x: root.pad
            y: bubble.card ? root.pad : (bubble.height - height) / 2
            spacing: 8

            Text {
                anchors.verticalCenter: parent.verticalCenter
                text: root.title
                color: root.titleColor
                font.pixelSize: 13
                font.weight: bubble.card ? Font.DemiBold : Font.Medium
            }

            Rectangle {
                visible: root.key !== ""
                anchors.verticalCenter: parent.verticalCenter
                width: keyText.implicitWidth + 12
                height: 20
                radius: height / 2
                color: root.theme ? root.theme.accent : "transparent"

                Text {
                    id: keyText

                    anchors.centerIn: parent
                    text: root.key
                    color: root.theme ? root.theme.accentText : "black"
                    font.pixelSize: 11
                    font.weight: Font.Bold
                }

            }

            Behavior on y {
                NumberAnimation {
                    duration: 220
                    easing.type: Easing.OutCubic
                }

            }

        }

        Text {
            id: descText

            x: root.pad
            y: titleRow.y + titleRow.height + 6
            width: root.descriptionWidth
            text: root.description
            wrapMode: Text.WordWrap
            color: root.descriptionColor
            font.pixelSize: 12
            lineHeight: 1.15
            // Fade in once the card has mostly grown
            opacity: root.expanded ? 1 : 0

            Behavior on opacity {
                SequentialAnimation {
                    PauseAnimation {
                        duration: root.expanded ? 120 : 0
                    }

                    NumberAnimation {
                        duration: 180
                    }

                }

            }

        }

        Behavior on width {
            NumberAnimation {
                duration: 260
                easing.type: Easing.OutCubic
            }

        }

        Behavior on height {
            NumberAnimation {
                duration: 260
                easing.type: Easing.OutCubic
            }

        }

        Behavior on radius {
            NumberAnimation {
                duration: 260
                easing.type: Easing.OutCubic
            }

        }

        Behavior on opacity {
            NumberAnimation {
                duration: 150
            }

        }

        Behavior on lift {
            NumberAnimation {
                duration: 250
                easing.type: Easing.OutQuad
            }

        }

    }

}
