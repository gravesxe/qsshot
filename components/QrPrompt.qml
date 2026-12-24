/*
 * Copyright (c) 2026 gravesxe
 *
 * This source code is licensed under the MIT license found in the
 * LICENSE file in the root directory of this source tree.
 */

// Shown when a screenshot has QR codes in it: each code with its text, and
// what to put on the clipboard. Like FormatPicker it is a full-screen layer
// that eats clicks; its keys (1, 2, 3, Escape, Q) are Shortcuts in shell.qml.

import QtQuick

Item {
    id: root

    property var theme: null
    // [{ text, x, y, w, h }], the box in pixels of `image`
    property var codes: []
    property string image: ""
    // What the Clipboard button says ("Image", "Path", ...)
    property string clipboardLabel: "Image"
    // Longer texts are hidden
    readonly property int maxText: 300
    readonly property int maxShown: 6

    readonly property bool several: codes.length > 1
    readonly property bool isLink: codes.length === 1 && host(codes[0].text) !== ""
    readonly property color textColor: theme ? theme.barText : "white"

    signal chosen(int n)
    signal cancelled()

    // The site a link really goes to: "https://bank.com@evil.com/" is evil.com
    function host(text) {
        const m = text.match(/^https?:\/\/([^\/?#\\\s]+)/i);
        return m ? m[1].slice(m[1].lastIndexOf("@") + 1) : "";
    }

    function shownText(text) {
        const n = Array.from(text).length;
        if (n <= maxText)
            return text;
        const h = host(text);
        return "Too long to show (" + n.toLocaleString(Qt.locale("en_GB"), "f", 0) + " characters)" + (h ? "\n" + h : "");
    }

    MouseArea {
        anchors.fill: parent
        acceptedButtons: Qt.AllButtons
        hoverEnabled: true
        onClicked: (mouse) => {
            if (mouse.button === Qt.RightButton)
                root.cancelled();
        }
        onWheel: (wheel) => {
            wheel.accepted = true;
        }
    }

    Rectangle {
        anchors.centerIn: parent
        width: content.width + 48
        height: content.height + 40
        radius: 20
        // Nearly opaque: often there is a QR code right behind it
        color: {
            const c = root.theme ? root.theme.barBackground : Qt.rgba(0.05, 0.07, 0.09, 1);
            return Qt.rgba(c.r, c.g, c.b, Math.max(c.a, 0.96));
        }
        border.color: root.theme ? root.theme.barBorder : "transparent"
        border.width: 1
        scale: root.visible ? 1 : 0.96

        Column {
            id: content

            anchors.centerIn: parent
            spacing: 16

            Text {
                anchors.horizontalCenter: parent.horizontalCenter
                text: root.several ? root.codes.length + " QR codes detected" : "QR code detected"
                color: root.textColor
                font.pixelSize: 17
                font.weight: Font.Bold
            }

            Grid {
                anchors.horizontalCenter: parent.horizontalCenter
                columns: Math.min(3, Math.max(1, root.codes.length))
                spacing: 20

                Repeater {
                    model: root.codes.slice(0, root.maxShown)

                    Column {
                        id: code

                        required property var modelData

                        width: root.several ? 220 : 420
                        spacing: 10

                        Image {
                            anchors.horizontalCenter: parent.horizontalCenter
                            width: root.several ? 120 : 160
                            height: width
                            source: root.image
                            sourceClipRect: Qt.rect(code.modelData.x, code.modelData.y, code.modelData.w, code.modelData.h)
                            fillMode: Image.PreserveAspectFit
                            cache: false
                            // Enlarged small codes stay crisp
                            smooth: code.modelData.w > width
                        }

                        Text {
                            width: parent.width
                            text: root.shownText(code.modelData.text)
                            // Never as markup: anyone can write a QR code
                            textFormat: Text.PlainText
                            wrapMode: Text.WrapAnywhere
                            maximumLineCount: 12
                            elide: Text.ElideRight
                            horizontalAlignment: Text.AlignHCenter
                            color: root.textColor
                            font.family: "monospace"
                            font.pixelSize: 13
                        }

                    }

                }

            }

            Text {
                anchors.horizontalCenter: parent.horizontalCenter
                visible: root.codes.length > root.maxShown
                text: "+" + (root.codes.length - root.maxShown) + " more"
                color: root.textColor
                font.pixelSize: 13
            }

            Text {
                anchors.horizontalCenter: parent.horizontalCenter
                text: "What should go on the clipboard?"
                color: root.textColor
                font.pixelSize: 14
            }

            Row {
                anchors.horizontalCenter: parent.horizontalCenter
                spacing: 10

                FileTypeButton {
                    theme: root.theme
                    title: "Copy"
                    label: root.clipboardLabel
                    tipKey: "1"
                    tipDescription: "What the Clipboard button is set to, as if there was no QR code."
                    onClicked: root.chosen(1)
                }

                FileTypeButton {
                    theme: root.theme
                    title: "Copy"
                    label: root.several ? "QR texts together" : root.isLink ? "QR link" : "QR text"
                    tipKey: "2"
                    tipDescription: root.several ? "Every code's text in one go, one per line." : "What the QR code says. Links are only copied, never opened."
                    onClicked: root.chosen(2)
                }

                FileTypeButton {
                    visible: root.several
                    theme: root.theme
                    title: "Copy"
                    label: "QR texts separately"
                    tipKey: "3"
                    tipDescription: "One clipboard entry per code, for a clipboard history. The first code is what pastes."
                    onClicked: root.chosen(3)
                }

            }

            Text {
                anchors.horizontalCenter: parent.horizontalCenter
                text: (root.several ? "1, 2 or 3" : "1 or 2") + " to choose · Esc, Q or right-click to go back"
                color: root.textColor
                opacity: 0.7
                font.pixelSize: 12
            }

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
