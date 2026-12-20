import QtQuick

Rectangle {
    id: root

    property var modes: []
    // One-shot capture buttons, rendered as a compact icon group after `actionsAfter`.
    property var actions: []
    property string actionsAfter: "window"
    property string mode: "region"
    property bool tempActive: false
    property bool editActive: false
    property bool shareActive: false
    property bool uploadActive: false
    property bool lensActive: false
    property bool ocrActive: false
    property bool translateActive: false
    property var theme: null
    // Each tab is as wide as its icon and label plus the same padding on
    // both sides, so short and long labels get even gaps
    property real tabPadding: 16
    property real actionItemSize: 44
    property real actionDividerSize: 20
    // Upright bar (left or right of the screen): tabs stacked, each a row
    // as wide as the widest tab, labels lined up on the left
    property bool vertical: false
    property real tabHeight: 42
    // Side the hover tips open on (towards the middle of the screen)
    property string tipSide: "above"
    readonly property real actionsWidth: actions.length > 0 ? actions.length * actionItemSize + actionDividerSize : 0
    // Settled length along the bar: only tabs on the bar count (toggled-on
    // actions collapse, [gui] hide removes some). shell.qml places the
    // action toggles from it.
    readonly property real targetMenuLength: modes.filter((m) => !isCollapsed(m)).reduce((w, m) => w + tabExtent(m), 0) + actionsWidth + 8
    // Upright: every tab is as wide as the widest one (all of them, so
    // turning an action on doesn't change the width)
    readonly property real widestTab: modes.reduce((w, m) => Math.max(w, tabWidth(m)), actionItemSize)
    readonly property real targetMenuWidth: vertical ? widestTab + 8 : targetMenuLength
    readonly property real targetMenuHeight: vertical ? targetMenuLength : 50
    readonly property var tabInfo: ({
        "region": {
            "icon": "󰒉",
            "label": "Region",
            "hint": "Select a region",
            "key": "R",
            "desc": "Drag to select an area. You can drag across monitors."
        },
        "window": {
            "icon": "󱂬",
            "label": "Window",
            "hint": "Select a window",
            "key": "W",
            "desc": "Hover a window and click to capture just that window."
        },
        "edit": {
            "icon": "󰏫",
            "label": "Edit",
            "hint": "Annotate after capture",
            "key": "E",
            "desc": "Open each capture in your editor before it is saved or copied."
        },
        "temp": {
            "icon": "󰅇",
            "label": "Temp",
            "hint": "Copy only, don't save",
            "key": "T",
            "desc": "Copy to the clipboard only. Nothing is kept in ~/Pictures."
        },
        "share": {
            "icon": "󰒗",
            "label": "Share",
            "hint": "Send to phone (KDE Connect)",
            "key": "K",
            "desc": "Send each capture to your phone with KDE Connect."
        },
        "upload": {
            "icon": "\u{F0167}",
            "label": "Upload",
            "hint": "Upload for a link",
            "key": "U",
            "desc": "Upload to a temporary public host (Litterbox by default) and copy the link. Anyone with the link can see it until it expires."
        },
        "lens": {
            "icon": "󰥷",
            "label": "Lens",
            "hint": "Image search",
            "key": "L",
            "desc": "Open image search (Google Lens, Yandex, TinEye, ...) in your browser with the capture on the clipboard. Press Ctrl+V there to search. shift + L picks the engines."
        },
        "ocr": {
            "icon": "\u{F113D}",
            "label": "Text",
            "hint": "Extract text (OCR) to clipboard",
            "key": "O",
            "desc": "Copy the text in the capture to the clipboard, read by a local vision model."
        },
        "translate": {
            "icon": "\u{F05CA}",
            "label": "Translate",
            "hint": "Translate the text",
            "key": "Y",
            "desc": "After OCR, open the text in Google Translate, DeepL or Bing Translator (set in config.toml). Turns OCR on."
        }
    })
    readonly property var actionInfo: ({
        "screen": {
            "icon": "󰹑",
            "hint": "This screen",
            "key": "S",
            "desc": "Capture the whole monitor this bar is on."
        },
        "allCombined": {
            "icon": "󰍺",
            "hint": "All monitors, combined",
            "key": "A",
            "desc": "Capture every monitor as one image, laid out like your desktop. Space between monitors comes out empty."
        },
        "allSeparate": {
            "icon": "󰋹",
            "hint": "All monitors, separate",
            "key": "shift + A",
            "desc": "Capture every monitor at the same moment, one image each. Clipboard, Lens and OCR use the focused monitor."
        }
    })

    signal modeSelected(string mode)
    signal tempToggled()
    signal editToggled()
    signal shareToggled()
    signal uploadToggled()
    signal lensToggled()
    signal ocrToggled()
    signal translateToggled()
    signal actionTriggered(string action)

    function isToggle(m) {
        return m === "edit" || m === "temp" || m === "share" || m === "upload" || m === "lens" || m === "ocr" || m === "translate";
    }

    function isCollapsed(m) {
        return (m === "edit" && editActive) || (m === "temp" && tempActive) || (m === "share" && shareActive) || (m === "upload" && uploadActive) || (m === "lens" && lensActive) || (m === "ocr" && ocrActive) || (m === "translate" && translateActive);
    }

    // Width of a tab. Mode tabs are measured bold (the selected one is
    // drawn bold), so selecting one never changes the layout.
    function tabWidth(m) {
        const info = tabInfo[m] || {
            "icon": "",
            "label": m
        };
        return Math.ceil((isToggle(m) ? tabFont : tabFontBold).advanceWidth(info.icon + "  " + info.label)) + 2 * tabPadding;
    }

    // Size of a tab along the bar
    function tabExtent(m) {
        return vertical ? tabHeight : tabWidth(m);
    }

    // Centre of a tab in the settled (target) layout, along the bar from
    // its left (or, upright, top) edge.
    function tabCenterX(name) {
        let x = 4;
        for (let i = 0; i < modes.length; i++) {
            const m = modes[i];
            if (m === name)
                return x + tabExtent(m) / 2;

            if (!isCollapsed(m))
                x += tabExtent(m);

            if (m === actionsAfter)
                x += actionsWidth;

        }
        return x;
    }

    height: targetMenuHeight
    width: targetMenuWidth
    radius: 25
    color: theme ? theme.barBackground : "transparent"
    border.color: theme ? theme.barBorder : "transparent"
    border.width: 1

    // Same font as the tab labels
    FontMetrics {
        id: tabFont

        font.pixelSize: 15
        font.weight: Font.Medium
    }

    FontMetrics {
        id: tabFontBold

        font.pixelSize: 15
        font.weight: Font.Bold
    }

    // Inline components don't share the file's id scope, so the bar is passed in as `bar`.
    component TabItem: Item {
        id: tabItem

        required property string modelData
        required property var bar
        readonly property var theme: bar.theme
        readonly property var info: bar.tabInfo[modelData] || {
            "icon": "",
            "label": modelData,
            "hint": "",
            "key": ""
        }
        property bool collapsed: bar.isCollapsed(modelData)

        width: bar.vertical ? bar.targetMenuWidth - 8 : (collapsed ? 0 : bar.tabWidth(modelData))
        height: bar.vertical ? (collapsed ? 0 : bar.tabHeight) : bar.tabHeight
        visible: width > 0

        MouseArea {
            id: tabMouse

            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onPressed: tabTip.dismiss()
            onClicked: {
                if (tabItem.modelData === "temp")
                    tabItem.bar.tempToggled();
                else if (tabItem.modelData === "edit")
                    tabItem.bar.editToggled();
                else if (tabItem.modelData === "share")
                    tabItem.bar.shareToggled();
                else if (tabItem.modelData === "upload")
                    tabItem.bar.uploadToggled();
                else if (tabItem.modelData === "lens")
                    tabItem.bar.lensToggled();
                else if (tabItem.modelData === "ocr")
                    tabItem.bar.ocrToggled();
                else if (tabItem.modelData === "translate")
                    tabItem.bar.translateToggled();
                else
                    tabItem.bar.modeSelected(tabItem.modelData);
            }
        }

        Text {
            x: tabItem.bar.vertical ? tabItem.bar.tabPadding : (parent.width - width) / 2
            anchors.verticalCenter: parent.verticalCenter
            text: tabItem.info.icon + "  " + tabItem.info.label
            // Always the plain look: the highlight pill, drawn on top,
            // carries its own copy of the selected label
            color: tabItem.theme ? tabItem.theme.barText : "white"
            font.weight: Font.Medium
            font.pixelSize: 15
            opacity: tabItem.collapsed ? 0 : 1

            Behavior on opacity {
                NumberAnimation {
                    duration: 150
                }

            }

        }

        // Name + key after 1s, description after 2s (same tooltip as the icon buttons)
        HoverTip {
            id: tabTip

            theme: tabItem.theme
            title: tabItem.info.hint
            description: tabItem.info.desc || ""
            key: tabItem.info.key
            side: tabItem.bar.tipSide
            hovering: tabMouse.containsMouse && !tabMouse.pressed && !tabItem.collapsed && tabItem.info.hint !== ""
        }

        Behavior on width {
            SpringAnimation {
                spring: 4
                damping: 0.25
                mass: 1
            }

        }

        Behavior on height {
            SpringAnimation {
                spring: 4
                damping: 0.25
                mass: 1
            }

        }

    }

    Grid {
        anchors.fill: parent
        anchors.margins: 4
        rows: root.vertical ? -1 : 1
        columns: root.vertical ? 1 : -1

        Repeater {
            model: root.modes.slice(0, root.modes.indexOf(root.actionsAfter) + 1)

            delegate: TabItem {
                bar: root
            }

        }

        Grid {
            id: actionGroup

            visible: root.actions.length > 0
            rows: root.vertical ? -1 : 1
            columns: root.vertical ? 1 : -1

            Item {
                width: root.vertical ? root.targetMenuWidth - 8 : root.actionDividerSize
                height: root.vertical ? root.actionDividerSize : root.tabHeight

                Rectangle {
                    anchors.centerIn: parent
                    width: root.vertical ? parent.width - 20 : 1
                    height: root.vertical ? 1 : parent.height - 20
                    color: theme ? theme.barBorder : "transparent"
                }

            }

            Repeater {
                model: root.actions

                delegate: Item {
                    id: actionItem

                    required property string modelData
                    readonly property var info: root.actionInfo[modelData] || {
                        "icon": "?",
                        "hint": modelData,
                        "key": ""
                    }

                    width: root.vertical ? root.targetMenuWidth - 8 : root.actionItemSize
                    height: root.vertical ? root.actionItemSize : root.tabHeight

                    Rectangle {
                        id: actionButton

                        anchors.centerIn: parent
                        width: root.tabHeight
                        height: root.tabHeight
                        radius: height / 2
                        color: actionMouse.containsMouse && theme ? Qt.rgba(theme.accent.r, theme.accent.g, theme.accent.b, 0.2) : "transparent"
                        scale: actionMouse.pressed ? 0.88 : 1

                        Text {
                            anchors.centerIn: parent
                            text: actionItem.info.icon
                            color: actionMouse.containsMouse ? (theme ? theme.accent : "white") : (theme ? theme.barText : "white")
                            font.pixelSize: 18
                            font.weight: Font.Medium

                            Behavior on color {
                                ColorAnimation {
                                    duration: 150
                                }

                            }

                        }

                        Behavior on color {
                            ColorAnimation {
                                duration: 150
                            }

                        }

                        Behavior on scale {
                            NumberAnimation {
                                duration: 350
                                easing.type: Easing.OutBack
                            }

                        }

                    }

                    MouseArea {
                        id: actionMouse

                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onPressed: actionTip.dismiss()
                        onClicked: root.actionTriggered(actionItem.modelData)
                    }

                    // Icon-only: name after 1s, description after 2s
                    HoverTip {
                        id: actionTip

                        theme: root.theme
                        title: actionItem.info.hint
                        description: actionItem.info.desc || ""
                        key: actionItem.info.key
                        side: root.tipSide
                        hovering: actionMouse.containsMouse && !actionMouse.pressed
                    }

                }

            }

        }

        Repeater {
            model: root.modes.slice(root.modes.indexOf(root.actionsAfter) + 1)

            delegate: TabItem {
                bar: root
            }

        }

    }

    Rectangle {
        id: highlight

        width: root.vertical ? root.targetMenuWidth - 8 : root.tabWidth(root.mode)
        height: root.tabHeight
        radius: height / 2
        color: theme ? theme.accent : "transparent"
        // From the target width, not `width`: that one is animating, and
        // each frame would hand x a new target and restart its animation
        x: root.vertical ? 4 : root.tabCenterX(root.mode) - root.tabWidth(root.mode) / 2
        y: root.vertical ? root.tabCenterX(root.mode) - root.tabHeight / 2 : 4
        // Drawn over the tab row and clipped to the pill: it covers the
        // plain labels and shows the selected-colour ones, so each label
        // changes colour exactly where the pill edge passes while it slides
        z: 1
        clip: true

        Repeater {
            model: root.modes.filter((m) => !root.isToggle(m))

            delegate: Text {
                required property string modelData
                readonly property var info: root.tabInfo[modelData] || {
                    "icon": "",
                    "label": modelData
                }

                x: root.vertical ? root.tabPadding : root.tabCenterX(modelData) - highlight.x - width / 2
                y: root.vertical ? root.tabCenterX(modelData) - highlight.y - height / 2 : (highlight.height - height) / 2
                text: info.icon + "  " + info.label
                color: root.theme ? root.theme.accentText : "black"
                font.weight: Font.Bold
                font.pixelSize: 15
            }

        }

        // One smooth ease-out, no bounce (a loose spring wobbled)
        Behavior on x {
            NumberAnimation {
                duration: 260
                easing.type: Easing.OutCubic
            }

        }

        Behavior on y {
            NumberAnimation {
                duration: 260
                easing.type: Easing.OutCubic
            }

        }

        Behavior on width {
            NumberAnimation {
                duration: 260
                easing.type: Easing.OutCubic
            }

        }

    }

    Behavior on width {
        SpringAnimation {
            spring: 4
            damping: 0.25
            mass: 1
        }

    }

    Behavior on height {
        SpringAnimation {
            spring: 4
            damping: 0.25
            mass: 1
        }

    }

}
